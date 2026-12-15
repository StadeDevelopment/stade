package dev.stade.transport.tor

import dev.stade.transport.LoopbackTestPorts
import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.security.MessageDigest
import java.util.concurrent.TimeUnit
import org.junit.Assume.assumeTrue
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

class RealTorControlProtocolTest {

    private val pinnedExecutableSha256 = "7d5a89b6cec99aab47420040ad86dd5fd5174192e71b6c201b0b10170ba57ebb"
    private val pinnedLibeventSha256 = "6dde3faf59255b7cf0cc20d0b3cdf78622266fbf13c534300b8884c76d89b739"

    private fun sha256(file: File): String =
        MessageDigest.getInstance("SHA-256").digest(file.readBytes()).joinToString("") { "%02x".format(it) }

    private fun approvedExecutable(): File {
        val path = System.getProperty("stade.realTor.executable")
        assumeTrue("the pinned Tor binary is only provided by the strict real Tor profile", path != null)
        val executable = File(checkNotNull(path))
        assertEquals(pinnedExecutableSha256, System.getProperty("stade.realTor.sha256"), "the runner must attest the pinned release")
        val signedSha256 = assertNotNull(System.getProperty("stade.realTor.signedSha256"))
        val signedLibeventSha256 = assertNotNull(System.getProperty("stade.realTor.signedLibeventSha256"))
        assertTrue(signedSha256 != pinnedExecutableSha256 && signedLibeventSha256 != pinnedLibeventSha256)
        assertEquals(signedSha256, sha256(executable), "the Tor binary must be the attested ad hoc signed copy")
        assertEquals(signedLibeventSha256, sha256(File(executable.parentFile, "libevent-2.1.7.dylib")))
        for ((name, pin) in listOf("tor" to pinnedExecutableSha256, "libevent-2.1.7.dylib" to pinnedLibeventSha256)) {
            val signed = File(executable.parentFile, name)
            val original = File(executable.parentFile, "$name.original")
            assertEquals(pin, sha256(original), "the unsigned original must match the pinned release")
            assertTrue(MachOSignatureDelta.onlySignatureAdded(original.readBytes(), signed.readBytes()), "ad hoc signing may only add the signature")
            assertTrue(SystemMacCodeSigner.verifiesStrictly(signed), "the ad hoc signature must verify strictly")
        }
        return executable
    }

    private class RawControl(port: Int, cookieHex: String) : AutoCloseable {
        private val socket = Socket().apply {
            soTimeout = 10_000
            connect(InetSocketAddress(LoopbackTestPorts.HOST, port), 2_000)
        }
        private val reader = BufferedReader(InputStreamReader(socket.getInputStream(), StandardCharsets.US_ASCII))
        private val writer = OutputStreamWriter(socket.getOutputStream(), StandardCharsets.US_ASCII)

        init {
            check(command("AUTHENTICATE $cookieHex").last().startsWith("250"))
        }

        fun command(line: String): List<String> {
            writer.write(line + "\r\n")
            writer.flush()
            val lines = mutableListOf<String>()
            while (true) {
                val raw = reader.readLine() ?: error("control connection closed")
                lines += raw
                if (raw.length >= 4 && raw[3] == ' ') return lines
            }
        }

        fun detachedOnions(): Set<String> =
            command("GETINFO onions/detached").flatMap { it.removePrefix("250-onions/detached=").removePrefix("250+onions/detached=").split(' ') }
                .map { it.trim() }.filter { it.length == 56 }.toSet()

        override fun close() {
            runCatching { socket.close() }
        }
    }

    private fun waitForCookie(file: File): String {
        val deadline = System.currentTimeMillis() + 30_000
        while (System.currentTimeMillis() < deadline) {
            if (file.exists() && file.length() == 32L) return file.readBytes().joinToString("") { "%02x".format(it) }
            Thread.sleep(100)
        }
        error("the real Tor process produced no control cookie")
    }

    private fun connectControl(): TorControlClient {
        val deadline = System.currentTimeMillis() + 30_000
        var last: Throwable? = null
        while (System.currentTimeMillis() < deadline) {
            try {
                return TorControlClient(LoopbackTestPorts.HOST, LoopbackTestPorts.CONNECTABLE, connectTimeoutMillis = 1_000)
            } catch (failure: Throwable) {
                last = failure
                Thread.sleep(150)
            }
        }
        throw IllegalStateException("the real Tor control port did not open", last)
    }

    @Test
    fun offlineRealTorAddsWithdrawsAndRestoresTheOnionWhileStayingWarm() {
        val executable = approvedExecutable()
        val root = Files.createTempDirectory("real-tor-control").toFile()
        val dataDir = File(root, "data").apply { mkdirs() }
        val cookieFile = File(dataDir, "control_auth_cookie")
        val torrc = File(dataDir, "torrc.runtime").apply {
            writeText(buildString {
                appendLine("DataDirectory ${dataDir.absolutePath}")
                appendLine("ClientOnly 1")
                appendLine("AvoidDiskWrites 1")
                appendLine("DisableNetwork 1")
                appendLine("SocksPort ${LoopbackTestPorts.HOST}:${LoopbackTestPorts.BIND_ONLY}")
                appendLine("ControlPort ${LoopbackTestPorts.HOST}:${LoopbackTestPorts.CONNECTABLE}")
                appendLine("CookieAuthentication 1")
                appendLine("CookieAuthFile ${cookieFile.absolutePath}")
                appendLine("SafeLogging 1")
                appendLine("Log notice stdout")
            })
        }
        val process = ProcessBuilder(executable.absolutePath, "-f", torrc.absolutePath)
            .redirectErrorStream(true)
            .redirectOutput(ProcessBuilder.Redirect.DISCARD)
            .start()
        try {
            val cookie = waitForCookie(cookieFile)
            val pid = process.pid()
            val owner = connectControl()
            val serviceId: String
            val privateKey: String
            try {
                owner.authenticate(cookie)
                assertFalse(owner.waitForBootstrap({ _, _ -> }, timeoutMillis = 3_000), "an offline Tor must not report a finished bootstrap")
                val onion = owner.addOnion(null, 80, LoopbackTestPorts.BIND_ONLY)
                serviceId = onion.serviceId
                privateKey = assertNotNull(onion.privateKey)
                assertEquals(56, serviceId.length)
            } finally {
                owner.close()
            }

            RawControl(LoopbackTestPorts.CONNECTABLE, cookie).use { observer ->
                assertTrue(serviceId in observer.detachedOnions(), "the onion must be registered with Tor")
            }

            val lock = connectControl()
            try {
                lock.authenticate(cookie)
                lock.delOnion(serviceId)
            } finally {
                lock.close()
            }
            RawControl(LoopbackTestPorts.CONNECTABLE, cookie).use { observer ->
                assertFalse(serviceId in observer.detachedOnions(), "a locked session must withdraw the onion")
                assertFalse(observer.command("GETINFO onions/current").any { serviceId in it })
            }
            assertTrue(process.isAlive, "withdrawal must keep the same Tor process warm")
            assertEquals(pid, process.pid())

            val stale = connectControl()
            try {
                stale.authenticate(cookie)
                assertFailsWith<IllegalStateException> { stale.delOnion(serviceId) }
            } finally {
                stale.close()
            }
            assertTrue(process.isAlive, "a stale withdrawal must not affect the warm runtime")

            val unlock = connectControl()
            try {
                unlock.authenticate(cookie)
                val restored = unlock.addOnion(privateKey, 80, LoopbackTestPorts.BIND_ONLY)
                assertEquals(serviceId, restored.serviceId, "unlocking must restore the same onion identity")
            } finally {
                unlock.close()
            }
            RawControl(LoopbackTestPorts.CONNECTABLE, cookie).use { observer ->
                assertTrue(serviceId in observer.detachedOnions())
            }
        } finally {
            process.destroy()
            val exited = process.waitFor(10, TimeUnit.SECONDS) || run {
                process.destroyForcibly()
                process.waitFor(10, TimeUnit.SECONDS)
            }
            root.deleteRecursively()
            assertTrue(exited, "the Tor process must exit when the grace ends")
        }
        assertFailsWith<Exception> {
            Socket().use { it.connect(InetSocketAddress(LoopbackTestPorts.HOST, LoopbackTestPorts.CONNECTABLE), 1_000) }
        }
    }
}

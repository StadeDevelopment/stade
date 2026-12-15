package dev.stade.transport.tor

import dev.stade.transport.LoopbackTestPorts
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue

class EmbeddedTorOnionKeyLifecycleTest {
    private class SealFailure : OnionKeyProtection {
        override fun seal(plaintext: ByteArray): ByteArray = throw java.io.IOException("synthetic seal failure")
        override fun open(record: ByteArray): ByteArray = throw java.io.IOException("synthetic open failure")
    }

    private fun <T> withFakeTor(action: (File, () -> TorLayout) -> T): T {
        val root = Files.createTempDirectory("embedded-tor-test").toFile()
        try {
            val torDir = File(root, "tor").apply { mkdirs() }
            val dataDir = File(torDir, "data").apply { mkdirs() }
            val java = File(System.getProperty("java.home"), "bin/java").path
            val classPath = System.getProperty("java.class.path").split(File.pathSeparator).joinToString(File.pathSeparator) { File(it).absolutePath }
            val executable = File(torDir, "fake-tor").apply {
                writeText("#!/bin/sh\nexec '$java' -cp '$classPath' ${FakeTorProcess::class.java.name} \"\$@\"\n")
                setExecutable(true, true)
            }
            return action(root) { TorLayout(torDir, executable, dataDir, null, null) }
        } finally {
            root.deleteRecursively()
        }
    }

    private fun manager(root: File, layout: () -> TorLayout, publication: OnionKeyPublication, protection: OnionKeyProtection) =
        EmbeddedTorManager(root, layoutProvider = layout, onionKeyProtection = protection, pidProvider = { 0L }, onionKeyPublication = publication,
            portProvider = LoopbackTestPorts::tor)

    @Test
    fun serviceStartsWithANewKeyAndRestartsWithTheSameIdentity() = OnionKeyPublication.entries.forEach { publication ->
        withFakeTor { root, layout ->
            runBlocking {
                withTimeout(60_000) {
                    val first = manager(root, layout, publication, SyntheticReversibleProtection())
                    val ready = first.ensureReady(0, TorBridgeConfig())
                    assertTrue(first.isAlive())
                    assertIs<TorStatus.Ready>(first.statusFlow.value)
                    val key = File(root, "tor/onion.key")
                    assertTrue(key.isFile)
                    assertFalse(String(key.readBytes(), Charsets.ISO_8859_1).contains("ED25519-V3"))
                    val stored = key.readBytes()
                    first.shutdown()
                    assertFalse(first.isAlive())

                    val second = manager(root, layout, publication, SyntheticReversibleProtection())
                    val restarted = second.ensureReady(0, TorBridgeConfig())
                    assertEquals(ready.onionHostname, restarted.onionHostname)
                    assertTrue(stored.contentEquals(key.readBytes()))
                    assertTrue(second.republishOnion())
                    second.shutdown()
                    assertFalse(second.isAlive())
                    assertTrue(File(root, "tor").list().orEmpty().none { it.startsWith(".onion-") })
                }
            }
        }
    }

    @Test
    fun keyCreationFailureStopsTheServiceCleanlyAndPublishesNoKey() = OnionKeyPublication.entries.forEach { publication ->
        withFakeTor { root, layout ->
            runBlocking {
                withTimeout(60_000) {
                    val failing = manager(root, layout, publication, SealFailure())
                    assertFailsWith<java.io.IOException> { failing.ensureReady(0, TorBridgeConfig()) }
                    assertFalse(failing.isAlive())
                    assertIs<TorStatus.Failed>(failing.statusFlow.value)
                    assertFalse(File(root, "tor/onion.key").exists())
                    assertTrue(File(root, "tor").list().orEmpty().none { it.startsWith(".onion-") })

                    val recovered = manager(root, layout, publication, SyntheticReversibleProtection())
                    recovered.ensureReady(0, TorBridgeConfig())
                    assertTrue(File(root, "tor/onion.key").isFile)
                    recovered.shutdown()
                    assertFalse(recovered.isAlive())
                }
            }
        }
    }

    @Test
    fun corruptKeyFailsClosedWithoutGeneratingANewIdentity() = OnionKeyPublication.entries.forEach { publication ->
        withFakeTor { root, layout ->
            runBlocking {
                withTimeout(60_000) {
                    val key = File(root, "tor/onion.key")
                    key.writeBytes("corrupt".toByteArray())
                    val failing = manager(root, layout, publication, SyntheticReversibleProtection())
                    assertFailsWith<IllegalStateException> { failing.ensureReady(0, TorBridgeConfig()) }
                    assertFalse(failing.isAlive())
                    assertIs<TorStatus.Failed>(failing.statusFlow.value)
                    assertEquals("corrupt", key.readText())
                    assertNull(File(root, "tor").list().orEmpty().firstOrNull { it.startsWith(".onion-") })
                }
            }
        }
    }

    @Test
    fun lockedRuntimeWithdrawsAndOnlyItsNewOwnerCanStopIt(): Unit = withFakeTor { root, layout ->
        runBlocking {
            withTimeout(60_000) {
                val runtime = EmbeddedTorManager(root, layoutProvider = layout,
                    onionKeyProtection = SyntheticReversibleProtection(), pidProvider = { 0L },
                    portProvider = LoopbackTestPorts::tor)
                val first = TorLease()
                val next = TorLease()
                try {
                    val original = runtime.claim(first, 31323, TorBridgeConfig())
                    first.retire()
                    runtime.release(first, runtime.lockDeadline())
                    assertTrue(runtime.isAlive())
                    assertFalse(assertIs<TorStatus.Ready>(runtime.statusFlow.value).published)
                    assertFalse(runtime.republishOnion())
                    val resumed = runtime.claim(next, 31324, TorBridgeConfig())
                    assertEquals(original.onionHostname, resumed.onionHostname)
                    assertEquals(31324, resumed.onionLocalPort)
                    assertTrue(resumed.onionPublished)
                    runtime.release(first, null)
                    assertTrue(runtime.isAlive())
                    File(root, "tor/reject-withdrawal").createNewFile()
                    next.retire()
                    runtime.release(next, runtime.lockDeadline())
                    assertFalse(runtime.isAlive())
                    assertIs<TorStatus.Idle>(runtime.statusFlow.value)
                } finally {
                    runtime.shutdown()
                }
            }
        }
    }
}

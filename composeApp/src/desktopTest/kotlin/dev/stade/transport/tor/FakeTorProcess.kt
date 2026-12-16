package dev.stade.transport.tor

import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import dev.stade.testing.JvmTestLauncher

object FakeTorProcess {
    private val random = SecureRandom()

    @JvmStatic
    fun main(args: Array<String>) {
        val torrc = File(args[args.indexOf("-f") + 1]).readLines()
        val controlPort = torrc.first { it.startsWith("ControlPort ") }.substringAfterLast(':').toInt()
        val cookieFile = File(torrc.first { it.startsWith("CookieAuthFile ") }.substringAfter(' '))
        JvmTestLauncher.exitWithParent()
        val server = listen(controlPort)
        cookieFile.writeBytes(ByteArray(32).also(random::nextBytes))
        println("[notice] Bootstrapped 100% (done): Done")
        System.out.flush()
        while (true) {
            val connection = server.accept()
            Thread { serve(connection) }.apply { isDaemon = true }.start()
        }
    }

    private fun listen(port: Int): ServerSocket {
        val deadline = System.currentTimeMillis() + 10_000
        while (true) {
            try {
                return ServerSocket(port, 8, InetAddress.getByName("127.0.0.1"))
            } catch (busy: java.net.BindException) {
                if (System.currentTimeMillis() >= deadline) throw busy
                Thread.sleep(50)
            }
        }
    }

    private fun serve(connection: Socket) = connection.use { socket ->
        val reader = BufferedReader(InputStreamReader(socket.getInputStream(), StandardCharsets.US_ASCII))
        val writer = OutputStreamWriter(socket.getOutputStream(), StandardCharsets.US_ASCII)
        fun reply(vararg lines: String) = synchronized(writer) {
            lines.forEach { writer.write(it + "\r\n") }
            writer.flush()
        }
        while (true) {
            val command = reader.readLine() ?: return
            when {
                command.startsWith("AUTHENTICATE") -> reply("250 OK")
                command == "GETINFO status/bootstrap-phase" ->
                    reply("250-status/bootstrap-phase=NOTICE BOOTSTRAP PROGRESS=100 TAG=done SUMMARY=\"Done\"", "250 OK")
                command.startsWith("SETEVENTS") -> reply("250 OK")
                command.startsWith("ADD_ONION ") -> {
                    val keyArgument = command.split(' ')[1]
                    val generated = keyArgument == "NEW:ED25519-V3"
                    val key = if (generated) "ED25519-V3:" + Base64.getEncoder().encodeToString(ByteArray(64).also(random::nextBytes)) else keyArgument
                    val serviceId = serviceIdOf(key)
                    if (generated) reply("250-ServiceID=$serviceId", "250-PrivateKey=$key", "250 OK")
                    else reply("250-ServiceID=$serviceId", "250 OK")
                    Thread {
                        Thread.sleep(100)
                        runCatching { reply("650 HS_DESC UPLOADED $serviceId UNKNOWN synthetic") }
                    }.apply { isDaemon = true }.start()
                }
                command.startsWith("DEL_ONION ") ->
                    if (File("reject-withdrawal").exists()) reply("552 Synthetic refusal") else reply("250 OK")
                command == "QUIT" -> {
                    reply("250 closing connection")
                    return
                }
                else -> reply("510 Unrecognized command")
            }
        }
    }

    fun serviceIdOf(key: String): String {
        val alphabet = "abcdefghijklmnopqrstuvwxyz234567"
        val digest = MessageDigest.getInstance("SHA-256").digest(key.toByteArray(StandardCharsets.US_ASCII))
        return (0 until 56).map { alphabet[((digest[it % digest.size].toInt() and 0xff) + it) % 32] }.joinToString("")
    }
}

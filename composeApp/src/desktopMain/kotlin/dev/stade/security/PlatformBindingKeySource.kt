package dev.stade.security

import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.TimeUnit

internal enum class PlatformBindingPurpose(val secretServiceName: String, val slotFileName: String) {
    VAULT("dev.stade.vault.kek.binding.v1", "vault-binding.secret-service"),
    ONION("dev.stade.tor.onion.binding.v1", "onion-binding.secret-service"),
}

internal interface PlatformBindingKeySource {
    fun load(provision: Boolean): ByteArray
    fun delete()
}

internal class SecretServiceBindingKeySource(
    private val directory: Path,
    private val purpose: PlatformBindingPurpose,
    private val executable: Path,
) : PlatformBindingKeySource {
    private val slotFile: Path get() = directory.resolve(purpose.slotFileName)

    override fun load(provision: Boolean): ByteArray {
        if (Files.exists(slotFile, NOFOLLOW_LINKS)) {
            return checkNotNull(lookup(readSlot())) { "Secret Service binding key unavailable" }
        }
        check(provision) { "Secret Service binding key is missing" }
        Files.createDirectories(directory)
        val slot = hex(ByteArray(SLOT_LEN).also { random.nextBytes(it) }).decodeToString()
        val key = ByteArray(KEY_LEN).also { random.nextBytes(it) }
        try {
            val encoded = hex(key)
            try {
                val (status, _) = run(listOf("store", "--label=${purpose.secretServiceName}") + attributes(slot), encoded)
                check(status == 0) { "Secret Service refused the binding key" }
            } finally {
                encoded.fill(0)
            }
            val stored = checkNotNull(lookup(slot)) { "Secret Service binding key was not stored" }
            try {
                check(MessageDigest.isEqual(stored, key)) { "Secret Service returned a different binding key" }
            } finally {
                stored.fill(0)
            }
            writeSlot(slot)
            return key
        } catch (failure: Throwable) {
            key.fill(0)
            throw failure
        }
    }

    override fun delete() {
        if (!Files.exists(slotFile, NOFOLLOW_LINKS)) return
        val (status, _) = run(listOf("clear") + attributes(readSlot()), null)
        check(status == 0) { "Secret Service did not remove the binding key" }
        Files.delete(slotFile)
    }

    private fun attributes(slot: String) = listOf("service", purpose.secretServiceName, "slot", slot)

    private fun lookup(slot: String): ByteArray? {
        val (status, output) = run(listOf("lookup") + attributes(slot), null)
        try {
            if (status != 0) return null
            var end = output.size
            while (end > 0 && (output[end - 1] == '\n'.code.toByte() || output[end - 1] == '\r'.code.toByte())) end--
            check(end == KEY_LEN * 2) { "Secret Service binding key is invalid" }
            return ByteArray(KEY_LEN) { index -> ((nibble(output[index * 2]) shl 4) or nibble(output[index * 2 + 1])).toByte() }
        } finally {
            output.fill(0)
        }
    }

    private fun run(arguments: List<String>, input: ByteArray?): Pair<Int, ByteArray> {
        val process = ProcessBuilder(listOf(executable.toString()) + arguments)
            .redirectError(ProcessBuilder.Redirect.DISCARD)
            .start()
        try {
            process.outputStream.use { stream -> if (input != null) stream.write(input) }
            check(process.waitFor(TIMEOUT_SECONDS, TimeUnit.SECONDS)) { "Secret Service did not respond" }
            val output = process.inputStream.use { it.readNBytes(MAX_OUTPUT_LEN + 1) }
            if (output.size > MAX_OUTPUT_LEN) {
                output.fill(0)
                error("Secret Service response is too large")
            }
            return process.exitValue() to output
        } finally {
            if (process.isAlive) process.destroyForcibly()
            process.inputStream.close()
        }
    }

    private fun readSlot(): String {
        check(Files.isRegularFile(slotFile, NOFOLLOW_LINKS) && Files.size(slotFile) == SLOT_LEN * 2L) {
            "Secret Service binding slot is invalid"
        }
        val slot = Files.readAllBytes(slotFile)
        check(slot.all { nibbleOrNull(it) != null }) { "Secret Service binding slot is invalid" }
        return slot.decodeToString()
    }

    private fun writeSlot(slot: String) {
        val temporary = Files.createTempFile(directory, ".binding-slot-", ".tmp")
        try {
            temporary.toFile().outputStream().use {
                it.write(slot.encodeToByteArray())
                it.fd.sync()
            }
            Files.createLink(slotFile, temporary)
        } finally {
            Files.deleteIfExists(temporary)
        }
    }

    private companion object {
        const val KEY_LEN = 32
        const val MAX_OUTPUT_LEN = KEY_LEN * 2 + 2
        const val SLOT_LEN = 16
        const val TIMEOUT_SECONDS = 30L
        val random = SecureRandom()
        val digits = "0123456789abcdef".encodeToByteArray()

        fun hex(bytes: ByteArray): ByteArray = ByteArray(bytes.size * 2) { index ->
            val value = bytes[index / 2].toInt() and 0xff
            digits[if (index % 2 == 0) value ushr 4 else value and 0x0f]
        }

        fun nibbleOrNull(byte: Byte): Int? = when (byte.toInt().toChar()) {
            in '0'..'9' -> byte - '0'.code.toByte()
            in 'a'..'f' -> byte - 'a'.code.toByte() + 10
            else -> null
        }

        fun nibble(byte: Byte): Int = checkNotNull(nibbleOrNull(byte)) { "Secret Service binding key is invalid" }
    }
}

internal fun linuxSecretServiceExecutable(): Path? =
    Path.of("/usr/bin/secret-tool").takeIf { Files.isExecutable(it) }

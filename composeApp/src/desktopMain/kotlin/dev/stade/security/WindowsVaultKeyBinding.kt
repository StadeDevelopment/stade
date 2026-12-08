package dev.stade.security

import com.sun.jna.platform.win32.Crypt32Util
import com.sun.jna.platform.win32.WinCrypt
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.StandardOpenOption.CREATE
import java.nio.file.StandardOpenOption.WRITE
import java.security.SecureRandom
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

internal class WindowsVaultKeyBinding(private val directory: Path) : VaultKeyBinding {
    override fun bind(input: ByteArray, provision: Boolean): ByteArray = locked {
        val record = directory.resolve("vault-binding.dpapi")
        val key = if (Files.exists(record, NOFOLLOW_LINKS)) {
            check(Files.isRegularFile(record, NOFOLLOW_LINKS) && Files.size(record) in 1..8192)
            Crypt32Util.cryptUnprotectData(Files.readAllBytes(record), PURPOSE, WinCrypt.CRYPTPROTECT_UI_FORBIDDEN, null)
        } else {
            check(provision) { "Windows vault binding is missing" }
            provision(record)
        }
        try {
            check(key.size == 32) { "Windows vault binding is invalid" }
            Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }.doFinal(input)
        } finally {
            key.fill(0)
        }
    }

    private fun provision(record: Path): ByteArray {
        val key = ByteArray(32).also { SecureRandom().nextBytes(it) }
        try {
            val sealed = Crypt32Util.cryptProtectData(key, PURPOSE, WinCrypt.CRYPTPROTECT_UI_FORBIDDEN, null, null)
            val temporary = Files.createTempFile(directory, ".vault-binding-", ".tmp")
            try {
                temporary.toFile().outputStream().use {
                    it.write(sealed)
                    it.fd.sync()
                }
                Files.createLink(record, temporary)
            } finally {
                Files.deleteIfExists(temporary)
            }
            return key
        } catch (failure: Throwable) {
            key.fill(0)
            throw failure
        }
    }

    override fun wipe() {
        locked { Files.deleteIfExists(directory.resolve("vault-binding.dpapi")) }
    }

    private fun <T> locked(block: () -> T): T = synchronized(LOCK) {
        Files.createDirectories(directory)
        FileChannel.open(directory.resolve("vault-binding.lock"), CREATE, WRITE, NOFOLLOW_LINKS).use { channel ->
            channel.lock().use { block() }
        }
    }

    private companion object {
        val LOCK = Any()
        val PURPOSE = "dev.stade.vault.kek.windows.dpapi.v1".encodeToByteArray()
    }
}

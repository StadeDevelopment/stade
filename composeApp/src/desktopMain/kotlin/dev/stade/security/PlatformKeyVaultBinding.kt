package dev.stade.security

import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path
import java.nio.file.StandardOpenOption.CREATE
import java.nio.file.StandardOpenOption.WRITE
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

internal class PlatformKeyVaultBinding(
    private val directory: Path,
    private val source: PlatformBindingKeySource,
) : VaultKeyBinding {
    override fun bind(input: ByteArray, provision: Boolean): ByteArray = locked {
        val key = source.load(provision)
        try {
            check(key.size == 32) { "Platform vault binding is invalid" }
            Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }.doFinal(input)
        } finally {
            key.fill(0)
        }
    }

    override fun wipe() {
        locked { source.delete() }
    }

    private fun <T> locked(block: () -> T): T = synchronized(LOCK) {
        Files.createDirectories(directory)
        FileChannel.open(directory.resolve("vault-binding.lock"), CREATE, WRITE, NOFOLLOW_LINKS).use { channel ->
            channel.lock().use { block() }
        }
    }

    private companion object {
        val LOCK = Any()
    }
}

package dev.stade.transport.tor

import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.nio.file.StandardOpenOption.READ
import java.nio.file.StandardOpenOption.WRITE
import java.nio.file.attribute.PosixFileAttributeView
import java.nio.file.attribute.PosixFilePermissions

internal class OnionKeyFile(private val file: Path) {
    fun read(): String? {
        val attributes = try {
            Files.readAttributes(file, java.nio.file.attribute.BasicFileAttributes::class.java, NOFOLLOW_LINKS)
        } catch (_: NoSuchFileException) {
            return null
        }
        check(attributes.isRegularFile && attributes.size() in 1..4096) { "Invalid Tor onion key file" }
        Files.getFileAttributeView(file, PosixFileAttributeView::class.java, NOFOLLOW_LINKS)
            ?.setPermissions(OWNER_ONLY)
        return Files.newInputStream(file, NOFOLLOW_LINKS).use {
            val bytes = ByteArray(4097)
            try {
                var size = 0
                while (size < bytes.size) {
                    val count = it.read(bytes, size, bytes.size - size)
                    if (count < 0) break
                    size += count
                }
                check(size in 1..4096) { "Invalid Tor onion key file" }
                String(bytes, 0, size, Charsets.US_ASCII).trim().also(::checkKey)
            } finally {
                bytes.fill(0)
            }
        }
    }

    fun create(key: String) {
        checkKey(key)
        val parent = Files.createDirectories(file.parent)
        val posix = Files.getFileAttributeView(parent, PosixFileAttributeView::class.java) != null
        val temporary = if (posix) {
            Files.createTempFile(parent, ".onion-", ".tmp", PosixFilePermissions.asFileAttribute(OWNER_ONLY))
        } else {
            Files.createTempFile(parent, ".onion-", ".tmp")
        }
        try {
            val bytes = key.toByteArray(Charsets.US_ASCII)
            try {
                FileChannel.open(temporary, WRITE).use { channel ->
                    val buffer = ByteBuffer.wrap(bytes)
                    while (buffer.hasRemaining()) channel.write(buffer)
                    channel.force(true)
                }
            } finally {
                bytes.fill(0)
            }
            Files.createLink(file, temporary)
            if (posix) FileChannel.open(parent, READ).use { it.force(true) }
        } finally {
            Files.deleteIfExists(temporary)
        }
    }

    private fun checkKey(key: String) {
        check(KEY.matches(key)) { "Invalid Tor onion key" }
    }

    private companion object {
        val OWNER_ONLY = PosixFilePermissions.fromString("rw-------")
        val KEY = Regex("ED25519-V3:[A-Za-z0-9+/]+={0,2}")
    }
}

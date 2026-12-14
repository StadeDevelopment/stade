package dev.stade.transport.tor

import java.nio.ByteBuffer
import java.nio.file.FileAlreadyExistsException
import java.nio.file.attribute.BasicFileAttributes
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.nio.file.StandardCopyOption.REPLACE_EXISTING
import java.nio.file.StandardOpenOption.CREATE
import java.nio.file.StandardOpenOption.READ
import java.nio.file.StandardOpenOption.WRITE
import java.nio.file.attribute.PosixFileAttributeView
import java.nio.file.attribute.PosixFilePermissions

interface OnionKeyProtection {
    fun seal(plaintext: ByteArray): ByteArray
    fun open(record: ByteArray): ByteArray
}

enum class OnionKeyPublication {
    HARD_LINK_NO_REPLACE,
    LOCKED_RENAME_NO_REPLACE;

    companion object {
        fun forRuntime(vmName: String? = System.getProperty("java.vm.name")): OnionKeyPublication =
            if (vmName == "Dalvik") LOCKED_RENAME_NO_REPLACE else HARD_LINK_NO_REPLACE
    }
}

internal class OnionKeyFile(
    private val file: Path,
    private val protection: OnionKeyProtection? = null,
    private val publication: OnionKeyPublication = OnionKeyPublication.forRuntime()
) {
    fun read(): String? = locked {
        val bytes = readRecord() ?: return@locked null
        try {
            if (bytes.size >= MAGIC.size && bytes.copyOfRange(0, MAGIC.size).contentEquals(MAGIC)) {
                val provider = checkNotNull(protection) { "Tor onion key protection unavailable" }
                val plaintext = provider.open(bytes.copyOfRange(MAGIC.size, bytes.size))
                try {
                    parse(plaintext)
                } finally {
                    plaintext.fill(0)
                }
            } else {
                val key = parse(bytes)
                if (protection != null) {
                    val sealed = protect(key)
                    writeRecord(sealed, replace = true)
                }
                key
            }
        } finally {
            bytes.fill(0)
        }
    }

    private fun readRecord(): ByteArray? {
        val attributes = try {
            Files.readAttributes(file, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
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
                bytes.copyOf(size)
            } finally {
                bytes.fill(0)
            }
        }
    }

    fun create(key: String) = locked {
        checkKey(key)
        val record = protect(key)
        try {
            writeRecord(record, replace = false)
        } finally {
            record.fill(0)
        }
    }

    fun encodeForRestore(key: ByteArray): ByteArray = locked {
        checkNotNull(protection) { "Tor onion key protection unavailable" }
        protect(parse(key))
    }

    private fun protect(key: String): ByteArray {
        val plaintext = key.toByteArray(Charsets.US_ASCII)
        val provider = protection ?: return plaintext
        try {
            val encrypted = provider.seal(plaintext)
            val opened = provider.open(encrypted)
            try {
                check(java.security.MessageDigest.isEqual(plaintext, opened)) { "Tor onion key seal verification failed" }
            } finally {
                opened.fill(0)
            }
            return MAGIC + encrypted
        } finally {
            plaintext.fill(0)
        }
    }

    private fun writeRecord(bytes: ByteArray, replace: Boolean) {
        val parent = file.parent
        requireRealDirectory(parent)
        if (!replace) requireAbsent()
        val posix = Files.getFileAttributeView(parent, PosixFileAttributeView::class.java) != null
        val temporary = if (posix) {
            Files.createTempFile(parent, TEMPORARY_PREFIX, TEMPORARY_SUFFIX, PosixFilePermissions.asFileAttribute(OWNER_ONLY))
        } else {
            Files.createTempFile(parent, TEMPORARY_PREFIX, TEMPORARY_SUFFIX)
        }
        try {
            FileChannel.open(temporary, WRITE).use { channel ->
                val buffer = ByteBuffer.wrap(bytes)
                while (buffer.hasRemaining()) channel.write(buffer)
                channel.force(true)
            }
            when {
                replace -> Files.move(temporary, file, ATOMIC_MOVE, REPLACE_EXISTING)
                publication == OnionKeyPublication.HARD_LINK_NO_REPLACE -> Files.createLink(file, temporary)
                else -> {
                    requireAbsent()
                    Files.move(temporary, file, ATOMIC_MOVE)
                }
            }
            if (posix) FileChannel.open(parent, READ).use { it.force(true) }
        } finally {
            Files.deleteIfExists(temporary)
        }
    }

    private fun <T> locked(action: () -> T): T = synchronized(LOCK) {
        Files.createDirectories(file.parent)
        requireRealDirectory(file.parent)
        val lock = file.resolveSibling(LOCK_NAME)
        FileChannel.open(lock, CREATE, WRITE, NOFOLLOW_LINKS).use { channel ->
            channel.lock().use {
                discardUnpublishedTemporaries()
                action()
            }
        }
    }

    private fun requireRealDirectory(directory: Path) {
        val attributes = Files.readAttributes(directory, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
        check(attributes.isDirectory && !attributes.isSymbolicLink) { "Invalid Tor onion key directory" }
    }

    private fun requireAbsent() {
        try {
            Files.readAttributes(file, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
        } catch (_: NoSuchFileException) {
            return
        }
        throw FileAlreadyExistsException(file.fileName.toString())
    }

    private fun discardUnpublishedTemporaries() {
        Files.newDirectoryStream(file.parent, "$TEMPORARY_PREFIX*$TEMPORARY_SUFFIX").use { entries ->
            entries.forEach { entry ->
                val attributes = Files.readAttributes(entry, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
                if (attributes.isRegularFile || attributes.isSymbolicLink) Files.deleteIfExists(entry)
            }
        }
    }

    private fun parse(bytes: ByteArray): String =
        String(bytes, Charsets.US_ASCII).trim().also(::checkKey)

    private fun checkKey(key: String) {
        check(KEY.matches(key)) { "Invalid Tor onion key" }
    }

    private companion object {
        val LOCK = Any()
        const val LOCK_NAME = "onion-key.lock"
        const val TEMPORARY_PREFIX = ".onion-"
        const val TEMPORARY_SUFFIX = ".tmp"
        val MAGIC = "SOK1".toByteArray(Charsets.US_ASCII)
        val OWNER_ONLY = PosixFilePermissions.fromString("rw-------")
        val KEY = Regex("ED25519-V3:[A-Za-z0-9+/]+={0,2}")
    }
}

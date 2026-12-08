package dev.stade.transport.tor

import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.attribute.PosixFileAttributeView
import java.nio.file.attribute.PosixFilePermissions
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull

class OnionKeyFileTest {
    @Test
    fun atomicCreatePreservesThePreviousKeyAndRestrictsPosixPermissions() {
        val directory = Files.createTempDirectory("onion-key-test")
        try {
            val path = directory.resolve("onion.key")
            val store = OnionKeyFile(path)
            val key = "ED25519-V3:" + "A".repeat(86) + "=="
            assertNull(store.read())
            store.create(key)
            assertFailsWith<FileAlreadyExistsException> { store.create("ED25519-V3:" + "B".repeat(86) + "==") }
            assertEquals(key, store.read())
            if (Files.getFileAttributeView(path, PosixFileAttributeView::class.java) != null) {
                assertEquals(PosixFilePermissions.fromString("rw-------"), Files.getPosixFilePermissions(path))
            }
        } finally {
            directory.toFile().deleteRecursively()
        }
    }
}

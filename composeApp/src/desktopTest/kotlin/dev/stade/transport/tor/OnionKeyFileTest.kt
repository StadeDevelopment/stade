package dev.stade.transport.tor

import java.io.File
import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.attribute.PosixFileAttributeView
import java.nio.file.attribute.PosixFilePermissions
import java.util.concurrent.Callable
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class OnionKeyFileTest {
    private val publications = OnionKeyPublication.entries

    private fun syntheticKey(fill: Char) = "ED25519-V3:" + fill.toString().repeat(86) + "=="

    private fun <T> inDirectory(action: (Path) -> T): T {
        val directory = Files.createTempDirectory("onion-key-test")
        try {
            return action(directory)
        } finally {
            directory.toFile().deleteRecursively()
        }
    }

    private fun temporaries(directory: Path): List<String> =
        directory.toFile().list().orEmpty().filter { it.startsWith(".onion-") && it.endsWith(".tmp") }

    private class FailingProtection : OnionKeyProtection {
        override fun seal(plaintext: ByteArray): ByteArray = throw java.io.IOException("synthetic seal failure")
        override fun open(record: ByteArray): ByteArray = throw java.io.IOException("synthetic open failure")
    }

    private class MismatchedProtection : OnionKeyProtection {
        override fun seal(plaintext: ByteArray) = plaintext.copyOf()
        override fun open(record: ByteArray) = ByteArray(record.size)
    }

    @Test
    fun runtimeSelectsRenamePublicationOnlyOnAndroid() {
        assertEquals(OnionKeyPublication.LOCKED_RENAME_NO_REPLACE, OnionKeyPublication.forRuntime("Dalvik"))
        assertEquals(OnionKeyPublication.HARD_LINK_NO_REPLACE, OnionKeyPublication.forRuntime("OpenJDK 64-Bit Server VM"))
        assertEquals(OnionKeyPublication.HARD_LINK_NO_REPLACE, OnionKeyPublication.forRuntime(null))
        assertEquals(OnionKeyPublication.HARD_LINK_NO_REPLACE, OnionKeyPublication.forRuntime())
    }

    @Test
    fun firstCreationIsReadBackAndReused() = publications.forEach { publication ->
        inDirectory { directory ->
            val path = directory.resolve("onion.key")
            val key = syntheticKey('A')
            assertNull(OnionKeyFile(path, publication = publication).read())
            OnionKeyFile(path, publication = publication).create(key)
            assertEquals(key, OnionKeyFile(path, publication = publication).read())
            assertEquals(key, OnionKeyFile(path, publication = publication).read())
            assertTrue(temporaries(directory).isEmpty())
        }
    }

    @Test
    fun existingKeyIsNeverOverwritten() = publications.forEach { publication ->
        inDirectory { directory ->
            val path = directory.resolve("onion.key")
            val store = OnionKeyFile(path, SyntheticReversibleProtection(), publication)
            store.create(syntheticKey('A'))
            val before = Files.readAllBytes(path)
            assertFailsWith<FileAlreadyExistsException> { store.create(syntheticKey('B')) }
            assertContentEquals(before, Files.readAllBytes(path))
            assertEquals(syntheticKey('A'), store.read())
            assertTrue(temporaries(directory).isEmpty())
        }
    }

    @Test
    fun concurrentCreationPublishesExactlyOneKeyInProcess() = publications.forEach { publication ->
        inDirectory { directory ->
            val path = directory.resolve("onion.key")
            val pool = Executors.newFixedThreadPool(8)
            try {
                val start = CountDownLatch(1)
                val keys = "ABCDEFGH".map { syntheticKey(it) }
                val outcomes = keys.map { key ->
                    pool.submit(Callable {
                        start.await()
                        runCatching { OnionKeyFile(path, SyntheticReversibleProtection(), publication).create(key) }.isSuccess
                    })
                }
                start.countDown()
                val results = outcomes.map { it.get(30, TimeUnit.SECONDS) }
                assertEquals(1, results.count { it })
                assertEquals(keys[results.indexOf(true)], OnionKeyFile(path, SyntheticReversibleProtection(), publication).read())
                assertTrue(temporaries(directory).isEmpty())
            } finally {
                pool.shutdownNow()
            }
        }
    }

    @Test
    fun concurrentCreationPublishesExactlyOneKeyAcrossProcesses() = publications.forEach { publication ->
        inDirectory { directory ->
            val path = directory.resolve("onion.key")
            val java = File(System.getProperty("java.home"), "bin/java").path
            val keys = "JKLM".map { syntheticKey(it) }
            val processes = keys.map { key ->
                ProcessBuilder(java, "-cp", System.getProperty("java.class.path"), OnionKeyCreatorProcess::class.java.name,
                    path.toString(), publication.name, key, (System.currentTimeMillis() + 1_500).toString())
                    .redirectErrorStream(true).start()
            }
            val codes = processes.map { process ->
                assertTrue(process.waitFor(60, TimeUnit.SECONDS))
                process.exitValue()
            }
            assertEquals(1, codes.count { it == 0 }, "exit codes $codes")
            assertTrue(codes.all { it == 0 || it == OnionKeyCreatorProcess.ALREADY_EXISTS })
            assertEquals(keys[codes.indexOf(0)], OnionKeyFile(path, SyntheticReversibleProtection(), publication).read())
            assertTrue(temporaries(directory).isEmpty())
        }
    }

    @Test
    fun unpublishedTemporaryFromInterruptedWriteIsIgnoredAndDiscarded() = publications.forEach { publication ->
        inDirectory { directory ->
            val path = directory.resolve("onion.key")
            Files.write(directory.resolve(".onion-123456.tmp"), "ED25519-V3:AAAA".toByteArray())
            Files.write(directory.resolve("onion-key.lock"), ByteArray(0))
            assertNull(OnionKeyFile(path, publication = publication).read())
            assertTrue(temporaries(directory).isEmpty())
            OnionKeyFile(path, publication = publication).create(syntheticKey('C'))
            assertEquals(syntheticKey('C'), OnionKeyFile(path, publication = publication).read())
        }
    }

    @Test
    fun interruptedWriteBesideAnExistingKeyKeepsTheExistingIdentity() = publications.forEach { publication ->
        inDirectory { directory ->
            val path = directory.resolve("onion.key")
            OnionKeyFile(path, SyntheticReversibleProtection(), publication).create(syntheticKey('D'))
            Files.write(directory.resolve(".onion-999.tmp"), ByteArray(40) { 1 })
            assertEquals(syntheticKey('D'), OnionKeyFile(path, SyntheticReversibleProtection(), publication).read())
            assertTrue(temporaries(directory).isEmpty())
        }
    }

    @Test
    fun corruptOrTruncatedKeyFailsClosedWithoutReplacement() = publications.forEach { publication ->
        inDirectory { directory ->
            val path = directory.resolve("onion.key")
            Files.write(path, "not a tor key".toByteArray())
            assertFailsWith<IllegalStateException> { OnionKeyFile(path, publication = publication).read() }
            assertFailsWith<FileAlreadyExistsException> { OnionKeyFile(path, publication = publication).create(syntheticKey('E')) }
            assertContentEquals("not a tor key".toByteArray(), Files.readAllBytes(path))
            Files.write(path, ByteArray(0))
            assertFailsWith<IllegalStateException> { OnionKeyFile(path, publication = publication).read() }
            Files.delete(path)
            OnionKeyFile(path, SyntheticReversibleProtection(), publication).create(syntheticKey('F'))
            val sealed = Files.readAllBytes(path)
            Files.write(path, sealed.copyOf(sealed.size / 2))
            assertFailsWith<IllegalStateException> { OnionKeyFile(path, SyntheticReversibleProtection(), publication).read() }
            assertFailsWith<IllegalStateException> { OnionKeyFile(path, publication = publication).read() }
        }
    }

    @Test
    fun symbolicLinksAreNeverFollowedOrReplaced() = publications.forEach { publication ->
        inDirectory { directory ->
            val outside = Files.createTempFile("onion-outside", ".key")
            try {
                Files.write(outside, syntheticKey('G').toByteArray())
                val keyDirectory = Files.createDirectories(directory.resolve("tor"))
                val path = keyDirectory.resolve("onion.key")
                Files.createSymbolicLink(path, outside)
                assertFailsWith<IllegalStateException> { OnionKeyFile(path, publication = publication).read() }
                assertFailsWith<FileAlreadyExistsException> { OnionKeyFile(path, publication = publication).create(syntheticKey('H')) }
                assertTrue(Files.isSymbolicLink(path))
                assertEquals(syntheticKey('G'), String(Files.readAllBytes(outside)))

                val linkedDirectory = directory.resolve("linked-tor")
                Files.createSymbolicLink(linkedDirectory, keyDirectory)
                assertFailsWith<IllegalStateException> {
                    OnionKeyFile(linkedDirectory.resolve("other.key"), publication = publication).create(syntheticKey('H'))
                }
                assertFalse(Files.exists(keyDirectory.resolve("other.key")))

                val lockDirectory = Files.createDirectories(directory.resolve("lock-test"))
                Files.createSymbolicLink(lockDirectory.resolve("onion-key.lock"), outside)
                assertFailsWith<java.io.IOException> {
                    OnionKeyFile(lockDirectory.resolve("onion.key"), publication = publication).create(syntheticKey('H'))
                }
                assertFalse(Files.exists(lockDirectory.resolve("onion.key")))
                assertEquals(syntheticKey('G'), String(Files.readAllBytes(outside)))
            } finally {
                Files.deleteIfExists(outside)
            }
        }
    }

    @Test
    fun publishedKeyIsOwnerOnly() = publications.forEach { publication ->
        inDirectory { directory ->
            val path = directory.resolve("onion.key")
            OnionKeyFile(path, publication = publication).create(syntheticKey('I'))
            if (Files.getFileAttributeView(path, PosixFileAttributeView::class.java) != null) {
                assertEquals(PosixFilePermissions.fromString("rw-------"), Files.getPosixFilePermissions(path))
                Files.setPosixFilePermissions(path, PosixFilePermissions.fromString("rw-r--r--"))
                OnionKeyFile(path, publication = publication).read()
                assertEquals(PosixFilePermissions.fromString("rw-------"), Files.getPosixFilePermissions(path))
            }
        }
    }

    @Test
    fun writeFailuresLeaveNoKeyAndNoTemporary() = publications.forEach { publication ->
        inDirectory { directory ->
            val path = directory.resolve("onion.key")
            assertFailsWith<java.io.IOException> { OnionKeyFile(path, FailingProtection(), publication).create(syntheticKey('J')) }
            assertFailsWith<IllegalStateException> { OnionKeyFile(path, MismatchedProtection(), publication).create(syntheticKey('J')) }
            assertFailsWith<IllegalStateException> { OnionKeyFile(path, publication = publication).create("ED25519-V3:not valid!") }
            assertFalse(Files.exists(path))
            assertTrue(temporaries(directory).isEmpty())
            val readOnly = Files.createDirectories(directory.resolve("read-only"))
            if (Files.getFileAttributeView(readOnly, PosixFileAttributeView::class.java) != null) {
                Files.write(readOnly.resolve("onion-key.lock"), ByteArray(0))
                Files.setPosixFilePermissions(readOnly, PosixFilePermissions.fromString("r-x------"))
                try {
                    assertFailsWith<java.io.IOException> {
                        OnionKeyFile(readOnly.resolve("onion.key"), publication = publication).create(syntheticKey('J'))
                    }
                    assertFalse(Files.exists(readOnly.resolve("onion.key")))
                } finally {
                    Files.setPosixFilePermissions(readOnly, PosixFilePermissions.fromString("rwx------"))
                }
            }
        }
    }

    @Test
    fun legacyPlaintextKeyIsSealedInPlace() = publications.forEach { publication ->
        inDirectory { directory ->
            val path = directory.resolve("onion.key")
            Files.write(path, syntheticKey('K').toByteArray())
            assertEquals(syntheticKey('K'), OnionKeyFile(path, SyntheticReversibleProtection(), publication).read())
            assertFalse(String(Files.readAllBytes(path), Charsets.ISO_8859_1).contains("ED25519-V3"))
            assertEquals(syntheticKey('K'), OnionKeyFile(path, SyntheticReversibleProtection(), publication).read())
            assertTrue(temporaries(directory).isEmpty())
        }
    }
}

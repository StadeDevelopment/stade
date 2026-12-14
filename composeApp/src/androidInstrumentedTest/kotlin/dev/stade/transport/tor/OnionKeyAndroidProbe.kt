package dev.stade.transport.tor

import android.os.Bundle
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import java.io.File
import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.attribute.PosixFilePermissions
import java.util.concurrent.Callable
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class OnionKeyAndroidProbe(private val cacheDir: File) {
    private class SyntheticProtection : OnionKeyProtection {
        override fun seal(plaintext: ByteArray) = plaintext.reversedArray().map { (it.toInt() xor 0x5a).toByte() }.toByteArray()
        override fun open(record: ByteArray) = record.map { (it.toInt() xor 0x5a).toByte() }.toByteArray().reversedArray()
    }

    private fun syntheticKey(fill: Char) = "ED25519-V3:" + fill.toString().repeat(86) + "=="

    fun run(results: Bundle): Boolean {
        val root = File(cacheDir, "onion-key-probe-" + System.nanoTime())
        check(root.mkdirs())
        try {
            val checks = linkedMapOf<String, Boolean>()
            checks["runtime_selects_rename"] = OnionKeyPublication.forRuntime() == OnionKeyPublication.LOCKED_RENAME_NO_REPLACE
            probeHardLink(root, results)
            checks["hard_link_strategy_fails_closed"] = hardLinkStrategyFailsClosed(root, results)
            checks["first_creation_and_reuse"] = firstCreationAndReuse(root)
            checks["no_overwrite"] = noOverwrite(root)
            checks["concurrent_creation"] = concurrentCreation(root)
            checks["interrupted_temporary_discarded"] = interruptedTemporaryDiscarded(root)
            checks["corrupt_key_fails_closed"] = corruptKeyFailsClosed(root)
            checks["symlink_rejected"] = symlinkRejected(root)
            checks["owner_only_permissions"] = ownerOnlyPermissions(root)
            checks.forEach { (name, passed) -> results.putString("check_$name", passed.toString()) }
            return checks.values.all { it }
        } finally {
            root.deleteRecursively()
        }
    }

    private fun directory(root: File, name: String): Path = File(root, name).apply { check(mkdirs()) }.toPath()

    private fun temporaries(directory: Path) =
        directory.toFile().list().orEmpty().count { it.startsWith(".onion-") && it.endsWith(".tmp") }

    private fun probeHardLink(root: File, results: Bundle) {
        val directory = directory(root, "link")
        val source = directory.resolve("source.tmp")
        Files.write(source, byteArrayOf(1))
        try {
            Files.createLink(directory.resolve("nio.key"), source)
            results.putString("nio_create_link", "SUCCEEDED")
        } catch (error: Exception) {
            results.putString("nio_create_link", error.javaClass.name)
            results.putString("nio_create_link_reason", (error as? java.nio.file.FileSystemException)?.reason ?: "none")
        }
        try {
            Os.link(source.toString(), directory.resolve("os.key").toString())
            results.putString("os_link", "SUCCEEDED")
        } catch (error: ErrnoException) {
            results.putString("os_link", "ErrnoException")
            results.putString("os_link_errno", OsConstants.errnoName(error.errno) ?: error.errno.toString())
        }
    }

    private fun hardLinkStrategyFailsClosed(root: File, results: Bundle): Boolean {
        val directory = directory(root, "hard-link-strategy")
        val path = directory.resolve("onion.key")
        val outcome = runCatching {
            OnionKeyFile(path, SyntheticProtection(), OnionKeyPublication.HARD_LINK_NO_REPLACE).create(syntheticKey('A'))
        }
        results.putString("hard_link_strategy", outcome.exceptionOrNull()?.javaClass?.name ?: "SUCCEEDED")
        return outcome.isFailure && !Files.exists(path) && temporaries(directory) == 0 ||
            outcome.isSuccess && OnionKeyFile(path, SyntheticProtection(), OnionKeyPublication.HARD_LINK_NO_REPLACE).read() == syntheticKey('A')
    }

    private fun store(path: Path) = OnionKeyFile(path, SyntheticProtection(), OnionKeyPublication.LOCKED_RENAME_NO_REPLACE)

    private fun firstCreationAndReuse(root: File): Boolean {
        val directory = directory(root, "create")
        val path = directory.resolve("onion.key")
        if (store(path).read() != null) return false
        store(path).create(syntheticKey('B'))
        return store(path).read() == syntheticKey('B') && store(path).read() == syntheticKey('B') && temporaries(directory) == 0 &&
            !String(Files.readAllBytes(path), Charsets.ISO_8859_1).contains("ED25519-V3")
    }

    private fun noOverwrite(root: File): Boolean {
        val path = directory(root, "overwrite").resolve("onion.key")
        store(path).create(syntheticKey('C'))
        val before = Files.readAllBytes(path)
        val rejected = runCatching { store(path).create(syntheticKey('D')) }.exceptionOrNull() is FileAlreadyExistsException
        return rejected && before.contentEquals(Files.readAllBytes(path)) && store(path).read() == syntheticKey('C')
    }

    private fun concurrentCreation(root: File): Boolean {
        val directory = directory(root, "concurrent")
        val path = directory.resolve("onion.key")
        val pool = Executors.newFixedThreadPool(8)
        try {
            val start = CountDownLatch(1)
            val keys = "EFGHIJKL".map { syntheticKey(it) }
            val outcomes = keys.map { key ->
                pool.submit(Callable {
                    start.await()
                    runCatching { store(path).create(key) }.isSuccess
                })
            }
            start.countDown()
            val results = outcomes.map { it.get(30, TimeUnit.SECONDS) }
            return results.count { it } == 1 && store(path).read() == keys[results.indexOf(true)] && temporaries(directory) == 0
        } finally {
            pool.shutdownNow()
        }
    }

    private fun interruptedTemporaryDiscarded(root: File): Boolean {
        val directory = directory(root, "interrupted")
        val path = directory.resolve("onion.key")
        Files.write(directory.resolve(".onion-1.tmp"), "ED25519-V3:AAAA".toByteArray())
        if (store(path).read() != null || temporaries(directory) != 0) return false
        store(path).create(syntheticKey('M'))
        return store(path).read() == syntheticKey('M')
    }

    private fun corruptKeyFailsClosed(root: File): Boolean {
        val path = directory(root, "corrupt").resolve("onion.key")
        Files.write(path, "corrupt".toByteArray())
        val readFails = runCatching { store(path).read() }.exceptionOrNull() is IllegalStateException
        val createRejected = runCatching { store(path).create(syntheticKey('N')) }.exceptionOrNull() is FileAlreadyExistsException
        return readFails && createRejected && String(Files.readAllBytes(path)) == "corrupt"
    }

    private fun symlinkRejected(root: File): Boolean {
        val directory = directory(root, "symlink")
        val outside = directory(root, "outside").resolve("target.key")
        Files.write(outside, syntheticKey('O').toByteArray())
        val path = directory.resolve("onion.key")
        Files.createSymbolicLink(path, outside)
        val readFails = runCatching { store(path).read() }.exceptionOrNull() is IllegalStateException
        val createRejected = runCatching { store(path).create(syntheticKey('P')) }.exceptionOrNull() is FileAlreadyExistsException
        return readFails && createRejected && Files.isSymbolicLink(path) && String(Files.readAllBytes(outside)) == syntheticKey('O')
    }

    private fun ownerOnlyPermissions(root: File): Boolean {
        val path = directory(root, "permissions").resolve("onion.key")
        store(path).create(syntheticKey('Q'))
        return Files.getPosixFilePermissions(path) == PosixFilePermissions.fromString("rw-------")
    }
}

package dev.stade.backup

import dev.stade.security.PortableVaultBackup
import dev.stade.security.Vault
import dev.stade.security.torIdentityPath
import dev.stade.transport.tor.OnionKeyFile
import dev.stade.transport.tor.OnionKeyProtection
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.nio.channels.FileChannel
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.nio.file.attribute.PosixFileAttributeView
import java.security.MessageDigest
import java.nio.file.attribute.PosixFilePermissions

class BackupTargets @JvmOverloads constructor(
    val vaultMetaPath: String,
    val databasePath: String,
    val onionKeyPath: String,
    val onionKeyProtection: OnionKeyProtection? = null
)

enum class RestoreFailure { WrongPassphrase, NotABackup, Damaged, Incomplete, WriteFailed, NewerVersion, RollbackIncomplete }

private val DB_SIDECAR_SUFFIXES = listOf("-wal", "-shm", "-journal")
private const val PREVIOUS_SUFFIX = ".restore-previous"
private const val ABSENT_SUFFIX = ".restore-absent"
private const val PENDING_SUFFIX = ".restore-pending"
private const val EARLIER_ASIDE_SUFFIX = ".prerestore"

private class RestoreSlot(val destination: File, val staged: File?)

sealed interface VerifyOutcome {
    data class Valid(val entries: List<BackupEntry>, val payloadBytes: Long, val onionKeyIncluded: Boolean) : VerifyOutcome
    data class Failed(val reason: RestoreFailure) : VerifyOutcome
}

internal enum class RestoreStep { Staged, Preserve, Replace, Rollback, Commit }

internal fun interface RestoreProbe {
    fun reached(step: RestoreStep, target: File)
}

private val NO_PROBE = RestoreProbe { _, _ -> }

sealed interface RestoreOutcome {
    data class Restored(val onionKeyIncluded: Boolean) : RestoreOutcome
    data class Failed(val reason: RestoreFailure) : RestoreOutcome
}

object StadeBackup {

    const val ENTRY_VAULT = "vault"
    const val ENTRY_DB = "db"
    const val ENTRY_ONION = "onion"

    @JvmOverloads
    fun targetsFor(vault: Vault, onionKeyProtection: OnionKeyProtection? = null): BackupTargets = BackupTargets(
        vaultMetaPath = vault.metaPath(),
        databasePath = vault.databasePath(),
        onionKeyPath = torIdentityPath(),
        onionKeyProtection = onionKeyProtection
    )

    fun export(out: OutputStream, passphrase: CharArray, targets: BackupTargets, portable: PortableVaultBackup? = null): Boolean {
        val meta = File(targets.vaultMetaPath)
        val db = File(targets.databasePath)
        if (!meta.isFile || !db.isFile) return false

        val encoded = meta.readBytes()
        val source = if (isBound(encoded)) {
            if (portable == null || passphrase.size < 8) return false
            val digest = MessageDigest.getInstance("SHA-256").digest(encoded)
            if (!MessageDigest.isEqual(portable.sourceDigest, digest)) return false
            portable.metadata
        } else encoded
        val sources = mutableListOf(
            BackupSource(ENTRY_VAULT, source.size.toLong()) { source.inputStream() },
            BackupSource(ENTRY_DB, db.length()) { db.inputStream() }
        )
        val onion = File(targets.onionKeyPath)
        val protection = targets.onionKeyProtection
        val portableOnion = protection?.let { OnionKeyFile(onion.toPath(), it).read()?.toByteArray(Charsets.US_ASCII) }
        try {
            if (portableOnion != null) {
                sources.add(BackupSource(ENTRY_ONION, portableOnion.size.toLong()) { portableOnion.inputStream() })
            } else if (protection == null && onion.isFile) {
                sources.add(BackupSource(ENTRY_ONION, onion.length()) { onion.inputStream() })
            }
            BackupArchive.write(out, passphrase, sources)
        } finally {
            portableOnion?.fill(0)
        }
        return true
    }

    fun verify(input: InputStream, passphrase: CharArray): VerifyOutcome {
        val outcome = BackupArchive.verify(input, passphrase)
        val ok = when (outcome) {
            is BackupVerifyOutcome.Ok -> outcome
            BackupVerifyOutcome.WrongPassphrase -> return VerifyOutcome.Failed(RestoreFailure.WrongPassphrase)
            BackupVerifyOutcome.NotABackup -> return VerifyOutcome.Failed(RestoreFailure.NotABackup)
            BackupVerifyOutcome.Damaged -> return VerifyOutcome.Failed(RestoreFailure.Damaged)
            BackupVerifyOutcome.NewerVersion -> return VerifyOutcome.Failed(RestoreFailure.NewerVersion)
        }
        val byName = ok.entries.associateBy { it.name }
        if (byName[ENTRY_VAULT] == null || byName[ENTRY_DB] == null) {
            return VerifyOutcome.Failed(RestoreFailure.Incomplete)
        }
        return VerifyOutcome.Valid(
            entries = ok.entries,
            payloadBytes = ok.payloadBytes,
            onionKeyIncluded = byName[ENTRY_ONION] != null
        )
    }

    fun recoverInterruptedRestore(targets: BackupTargets): Boolean =
        runCatching { recover(targets, NO_PROBE) }.isSuccess

    fun restore(
        input: InputStream,
        passphrase: CharArray,
        targets: BackupTargets,
        scratch: File
    ): RestoreOutcome = restore(input, passphrase, targets, scratch, NO_PROBE)

    internal fun restore(
        input: InputStream,
        passphrase: CharArray,
        targets: BackupTargets,
        scratch: File,
        probe: RestoreProbe
    ): RestoreOutcome {
        val outcome = BackupArchive.read(input, passphrase, scratch)
        val ok = when (outcome) {
            is BackupReadOutcome.Ok -> outcome
            BackupReadOutcome.WrongPassphrase -> return RestoreOutcome.Failed(RestoreFailure.WrongPassphrase)
            BackupReadOutcome.NotABackup -> return RestoreOutcome.Failed(RestoreFailure.NotABackup)
            BackupReadOutcome.Damaged -> return RestoreOutcome.Failed(RestoreFailure.Damaged)
            BackupReadOutcome.NewerVersion -> return RestoreOutcome.Failed(RestoreFailure.NewerVersion)
        }

        val slots = mutableListOf<RestoreSlot>()
        try {
            val byName = ok.entries.associateBy { it.name }
            val meta = byName[ENTRY_VAULT]
            val db = byName[ENTRY_DB]
            if (meta == null || db == null) {
                return RestoreOutcome.Failed(RestoreFailure.Incomplete)
            }
            if (!recoverInterruptedRestore(targets)) {
                return RestoreOutcome.Failed(RestoreFailure.RollbackIncomplete)
            }
            val onion = byName[ENTRY_ONION]
            try {
                val metaDestination = File(targets.vaultMetaPath)
                val metaTmp = stage(ok.payload, meta, metaDestination)
                slots.add(RestoreSlot(metaDestination, metaTmp))
                if (meta.length >= 5 && isBound(metaTmp.inputStream().use { input ->
                        ByteArray(5).also { java.io.DataInputStream(input).readFully(it) }
                    })
                ) {
                    return RestoreOutcome.Failed(RestoreFailure.Incomplete)
                }
                val dbDestination = File(targets.databasePath)
                slots.add(RestoreSlot(dbDestination, stage(ok.payload, db, dbDestination)))
                DB_SIDECAR_SUFFIXES.forEach { slots.add(RestoreSlot(File(dbDestination.parentFile, dbDestination.name + it), null)) }
                if (onion != null) {
                    val destination = File(targets.onionKeyPath)
                    destination.parentFile?.mkdirs()
                    val protection = targets.onionKeyProtection
                    val onionTmp = if (protection == null) stage(ok.payload, onion, destination)
                        else stageProtectedOnion(ok.payload, onion, destination, protection)
                    slots.add(RestoreSlot(destination, onionTmp))
                }
                slots.forEach { slot -> slot.staged?.let { probe.reached(RestoreStep.Staged, slot.destination) } }
                if (slots.any { it.destination.exists() && !it.destination.isFile }) {
                    return RestoreOutcome.Failed(RestoreFailure.WriteFailed)
                }
            } catch (_: Exception) {
                return RestoreOutcome.Failed(RestoreFailure.WriteFailed)
            }

            try {
                slots.forEach { slot -> preserve(slot.destination, probe) }
                syncDirectories(slots)
            } catch (_: Exception) {
                slots.forEach { slot -> discardMarkers(slot.destination) }
                return RestoreOutcome.Failed(RestoreFailure.WriteFailed)
            }

            val pending = pendingMarker(targets)
            try {
                writeDurably(pending, ByteArray(0))
                syncDirectory(pending.parentFile)
            } catch (_: Exception) {
                runCatching { Files.deleteIfExists(pending.toPath()) }
                slots.forEach { slot -> discardMarkers(slot.destination) }
                return RestoreOutcome.Failed(RestoreFailure.WriteFailed)
            }

            try {
                slots.forEach { slot ->
                    probe.reached(RestoreStep.Replace, slot.destination)
                    val staged = slot.staged
                    if (staged != null) replaceAtomically(staged, slot.destination)
                    else Files.deleteIfExists(slot.destination.toPath())
                }
                syncDirectories(slots)
            } catch (_: Exception) {
                val rolledBack = runCatching {
                    slots.forEach { slot -> rollBack(slot.destination, probe) }
                    syncDirectories(slots)
                    Files.delete(pending.toPath())
                    syncDirectory(pending.parentFile)
                }.isSuccess
                if (!rolledBack) return RestoreOutcome.Failed(RestoreFailure.RollbackIncomplete)
                slots.forEach { slot -> discardMarkers(slot.destination) }
                return RestoreOutcome.Failed(RestoreFailure.WriteFailed)
            }

            Files.delete(pending.toPath())
            syncDirectory(pending.parentFile)
            probe.reached(RestoreStep.Commit, File(targets.databasePath))
            slots.forEach { slot -> discardMarkers(slot.destination) }
            if (onion != null) restrictPermissions(File(targets.onionKeyPath))
            return RestoreOutcome.Restored(onionKeyIncluded = onion != null)
        } catch (_: Exception) {
            return RestoreOutcome.Failed(
                if (pendingMarker(targets).exists()) RestoreFailure.RollbackIncomplete else RestoreFailure.WriteFailed
            )
        } finally {
            slots.forEach { slot -> slot.staged?.let { runCatching { Files.deleteIfExists(it.toPath()) } } }
            runCatching { ok.payload.delete() }
        }
    }

    private fun restoreFiles(targets: BackupTargets): List<File> {
        val db = File(targets.databasePath)
        return listOf(File(targets.vaultMetaPath), db) +
            DB_SIDECAR_SUFFIXES.map { File(db.parentFile, db.name + it) } +
            File(targets.onionKeyPath)
    }

    private fun pendingMarker(targets: BackupTargets): File =
        File(targets.vaultMetaPath).let { File(it.parentFile, it.name + PENDING_SUFFIX) }

    private fun previousOf(file: File) = File(file.parentFile, file.name + PREVIOUS_SUFFIX)

    private fun absentOf(file: File) = File(file.parentFile, file.name + ABSENT_SUFFIX)

    private fun recover(targets: BackupTargets, probe: RestoreProbe) {
        val files = restoreFiles(targets)
        val pending = pendingMarker(targets)
        if (pending.exists()) {
            files.forEach { rollBack(it, probe) }
            files.mapNotNull { it.parentFile }.distinct().forEach { syncDirectory(it) }
            Files.delete(pending.toPath())
            syncDirectory(pending.parentFile)
        }
        files.forEach { discardMarkers(it) }
        files.forEach { file ->
            val earlier = File(file.parentFile, file.name + EARLIER_ASIDE_SUFFIX)
            if (!file.exists() && earlier.isFile) {
                replaceAtomically(earlier, file)
                file.parentFile?.let { syncDirectory(it) }
            }
        }
    }

    private fun preserve(destination: File, probe: RestoreProbe) {
        val previous = previousOf(destination)
        val absent = absentOf(destination)
        Files.deleteIfExists(previous.toPath())
        Files.deleteIfExists(absent.toPath())
        if (destination.exists()) {
            probe.reached(RestoreStep.Preserve, destination)
            Files.copy(
                destination.toPath(), previous.toPath(),
                StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.COPY_ATTRIBUTES
            )
            FileChannel.open(previous.toPath(), StandardOpenOption.WRITE).use { it.force(true) }
        } else {
            destination.parentFile?.let { Files.createDirectories(it.toPath()) }
            writeDurably(absent, ByteArray(0))
        }
    }

    private fun rollBack(destination: File, probe: RestoreProbe) {
        val previous = previousOf(destination)
        val absent = absentOf(destination)
        if (!previous.exists() && !absent.exists()) return
        probe.reached(RestoreStep.Rollback, destination)
        if (previous.isFile) replaceAtomically(previous, destination)
        else if (absent.exists()) Files.deleteIfExists(destination.toPath())
    }

    private fun discardMarkers(destination: File) {
        runCatching { Files.deleteIfExists(previousOf(destination).toPath()) }
        runCatching { Files.deleteIfExists(absentOf(destination).toPath()) }
    }

    private fun replaceAtomically(source: File, destination: File) {
        try {
            Files.move(source.toPath(), destination.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } catch (_: AtomicMoveNotSupportedException) {
            Files.move(source.toPath(), destination.toPath(), StandardCopyOption.REPLACE_EXISTING)
        }
    }

    private fun writeDurably(file: File, bytes: ByteArray) {
        file.parentFile?.let { Files.createDirectories(it.toPath()) }
        Files.deleteIfExists(file.toPath())
        createOwnerOnly(file.toPath())
        FileChannel.open(file.toPath(), StandardOpenOption.WRITE).use { channel ->
            channel.write(java.nio.ByteBuffer.wrap(bytes))
            channel.force(true)
        }
    }

    private fun createOwnerOnly(path: Path) {
        val posix = path.parent?.let { Files.getFileAttributeView(it, PosixFileAttributeView::class.java) } != null
        if (posix) {
            Files.createFile(path, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")))
        } else {
            Files.createFile(path)
        }
    }

    private fun syncDirectories(slots: List<RestoreSlot>) {
        slots.mapNotNull { it.destination.parentFile }.distinct().forEach { syncDirectory(it) }
    }

    private fun syncDirectory(directory: File?) {
        if (directory == null) return
        if (Files.getFileAttributeView(directory.toPath(), PosixFileAttributeView::class.java) == null) return
        runCatching { FileChannel.open(directory.toPath(), StandardOpenOption.READ).use { it.force(true) } }
    }

    private fun stageProtectedOnion(payload: File, entry: BackupEntry, dest: File, protection: OnionKeyProtection): File {
        check(entry.length in 1..4096)
        val plaintext = ByteArray(entry.length.toInt())
        val encrypted = try {
            java.io.RandomAccessFile(payload, "r").use { source ->
                source.seek(entry.offset)
                source.readFully(plaintext)
            }
            OnionKeyFile(dest.toPath(), protection).encodeForRestore(plaintext)
        } finally {
            plaintext.fill(0)
        }
        val directory = checkNotNull(dest.parentFile).toPath()
        val file = if (Files.getFileAttributeView(directory, java.nio.file.attribute.PosixFileAttributeView::class.java) != null) {
            Files.createTempFile(directory, ".onion-", ".restore",
                PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")))
        } else {
            Files.createTempFile(directory, ".onion-", ".restore")
        }.toFile()
        try {
            file.outputStream().use { output ->
                output.write(encrypted)
                output.fd.sync()
            }
            return file
        } catch (failure: Exception) {
            runCatching { file.delete() }
            throw failure
        }
    }

    private fun isBound(metadata: ByteArray): Boolean =
        metadata.size >= 5 && metadata.copyOfRange(0, 4).contentEquals("STDV".encodeToByteArray()) && metadata[4] == 3.toByte()

    private fun stage(payload: File, entry: BackupEntry, dest: File): File {
        dest.parentFile?.mkdirs()
        val tmp = File(dest.parentFile, dest.name + ".restore")
        Files.deleteIfExists(tmp.toPath())
        createOwnerOnly(tmp.toPath())
        payload.inputStream().use { source ->
            var skipped = 0L
            while (skipped < entry.offset) {
                val n = source.skip(entry.offset - skipped)
                if (n <= 0) throw IllegalStateException("payload truncated")
                skipped += n
            }
            java.io.FileOutputStream(tmp).use { sink ->
                val buffer = ByteArray(64 * 1024)
                var remaining = entry.length
                while (remaining > 0) {
                    val n = source.read(buffer, 0, minOf(remaining, buffer.size.toLong()).toInt())
                    if (n <= 0) throw IllegalStateException("payload truncated")
                    sink.write(buffer, 0, n)
                    remaining -= n
                }
                sink.fd.sync()
            }
        }
        return tmp
    }

    private fun restrictPermissions(file: File) {
        runCatching {
            Files.setPosixFilePermissions(file.toPath(), PosixFilePermissions.fromString("rw-------"))
        }
    }
}

package dev.stade.backup

import dev.stade.security.PortableVaultBackup
import dev.stade.security.Vault
import dev.stade.security.torIdentityPath
import dev.stade.transport.tor.OnionKeyFile
import dev.stade.transport.tor.OnionKeyProtection
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.nio.file.Files
import java.security.MessageDigest
import java.nio.file.attribute.PosixFilePermissions

class BackupTargets @JvmOverloads constructor(
    val vaultMetaPath: String,
    val databasePath: String,
    val onionKeyPath: String,
    val onionKeyProtection: OnionKeyProtection? = null
)

enum class RestoreFailure { WrongPassphrase, NotABackup, Damaged, Incomplete, WriteFailed, NewerVersion }

private val DB_SIDECAR_SUFFIXES = listOf("-wal", "-shm", "-journal")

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

    fun recoverInterruptedRestore(targets: BackupTargets): Boolean = true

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

        val staged = mutableListOf<Pair<File, File>>()
        try {
            val byName = ok.entries.associateBy { it.name }
            val meta = byName[ENTRY_VAULT]
            val db = byName[ENTRY_DB]
            if (meta == null || db == null) {
                return RestoreOutcome.Failed(RestoreFailure.Incomplete)
            }

            val metaTmp = stage(ok.payload, meta, File(targets.vaultMetaPath))
            if (meta.length >= 5 && isBound(metaTmp.inputStream().use { input ->
                    ByteArray(5).also { java.io.DataInputStream(input).readFully(it) }
                })
            ) {
                metaTmp.delete()
                return RestoreOutcome.Failed(RestoreFailure.Incomplete)
            }
            staged.add(metaTmp to File(targets.vaultMetaPath))
            val dbTmp = stage(ok.payload, db, File(targets.databasePath))
            staged.add(dbTmp to File(targets.databasePath))

            val onion = byName[ENTRY_ONION]
            var onionTmp: File? = null
            if (onion != null) {
                File(targets.onionKeyPath).parentFile?.mkdirs()
                val destination = File(targets.onionKeyPath)
                val protection = targets.onionKeyProtection
                onionTmp = if (protection == null) stage(ok.payload, onion, destination)
                    else stageProtectedOnion(ok.payload, onion, destination, protection)
                staged.add(onionTmp to File(targets.onionKeyPath))
            }

            staged.forEach { (_, dest) -> probe.reached(RestoreStep.Staged, dest) }
            val displaced = mutableListOf<Pair<File, File>>()
            var promoted = true
            for ((tmp, dest) in staged) {
                if (dest.exists()) {
                    probe.reached(RestoreStep.Preserve, dest)
                    val aside = File(dest.parentFile, dest.name + ".prerestore")
                    runCatching { aside.delete() }
                    val movedAside = dest.renameTo(aside) || runCatching {
                        dest.copyTo(aside, overwrite = true)
                        dest.delete()
                    }.getOrDefault(false)
                    if (!movedAside) {
                        promoted = false
                        break
                    }
                    displaced.add(dest to aside)
                }
                probe.reached(RestoreStep.Replace, dest)
                if (!promote(tmp, dest)) {
                    promoted = false
                    break
                }
            }

            if (!promoted) {
                displaced.forEach { (dest, aside) ->
                    runCatching {
                        probe.reached(RestoreStep.Rollback, dest)
                        dest.delete()
                        if (!aside.renameTo(dest)) aside.copyTo(dest, overwrite = true)
                    }
                }
                staged.forEach { (tmp, _) -> runCatching { tmp.delete() } }
                return RestoreOutcome.Failed(RestoreFailure.WriteFailed)
            }

            val live = File(targets.databasePath)
            val plaintextRemoved = runCatching {
                DB_SIDECAR_SUFFIXES.forEach { File(live.parentFile, live.name + it).delete() }
                DB_SIDECAR_SUFFIXES.none { File(live.parentFile, live.name + it).exists() }
            }.getOrDefault(false)
            if (!plaintextRemoved) {
                displaced.forEach { (dest, aside) ->
                    runCatching {
                        dest.delete()
                        if (!aside.renameTo(dest)) aside.copyTo(dest, overwrite = true)
                    }
                }
                return RestoreOutcome.Failed(RestoreFailure.WriteFailed)
            }

            probe.reached(RestoreStep.Commit, live)
            displaced.forEach { (_, aside) -> runCatching { aside.delete() } }
            onionTmp?.let { restrictPermissions(File(targets.onionKeyPath)) }
            return RestoreOutcome.Restored(onionKeyIncluded = onion != null)
        } catch (_: Exception) {
            return RestoreOutcome.Failed(RestoreFailure.WriteFailed)
        } finally {
            staged.forEach { (temporary, _) -> runCatching { temporary.delete() } }
            runCatching { ok.payload.delete() }
        }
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
        payload.inputStream().use { source ->
            var skipped = 0L
            while (skipped < entry.offset) {
                val n = source.skip(entry.offset - skipped)
                if (n <= 0) throw IllegalStateException("payload truncated")
                skipped += n
            }
            tmp.outputStream().use { sink ->
                val buffer = ByteArray(64 * 1024)
                var remaining = entry.length
                while (remaining > 0) {
                    val n = source.read(buffer, 0, minOf(remaining, buffer.size.toLong()).toInt())
                    if (n <= 0) throw IllegalStateException("payload truncated")
                    sink.write(buffer, 0, n)
                    remaining -= n
                }
            }
        }
        return tmp
    }

    private fun promote(tmp: File, dest: File): Boolean {
        if (tmp.renameTo(dest)) return true
        if (dest.exists() && !dest.delete()) return false
        if (tmp.renameTo(dest)) return true
        return runCatching {
            tmp.copyTo(dest, overwrite = true)
            tmp.delete()
            true
        }.getOrDefault(false)
    }

    private fun restrictPermissions(file: File) {
        runCatching {
            Files.setPosixFilePermissions(file.toPath(), PosixFilePermissions.fromString("rw-------"))
        }
    }
}

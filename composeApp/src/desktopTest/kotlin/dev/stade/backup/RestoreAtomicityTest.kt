package dev.stade.backup

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.nio.file.Files
import java.nio.file.attribute.PosixFileAttributeView
import java.nio.file.attribute.PosixFilePermission
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlin.test.fail

private class SimulatedProcessDeath : Error("simulated process death")

private const val PASSPHRASE = "a-long-enough-passphrase"
private val TRANSIENT_SUFFIXES = listOf(".restore", ".restore-previous", ".restore-absent", ".restore-pending")

private class Generation(val meta: String, val db: String, val onion: String)

private val ORIGINAL = Generation("ORIGINAL-META", "ORIGINAL-DB", "ORIGINAL-ONION")
private val RESTORED = Generation("BACKUP-META", "BACKUP-DB", "BACKUP-ONION")

private class RestoreInstall(val root: File) {
    val targets = BackupTargets(
        vaultMetaPath = File(root, "stade.vault").absolutePath,
        databasePath = File(root, "stade.db").absolutePath,
        onionKeyPath = File(root, "tor/hs/hs_ed25519_secret_key").absolutePath
    )
    val meta get() = File(targets.vaultMetaPath)
    val db get() = File(targets.databasePath)
    val onion get() = File(targets.onionKeyPath)
    val wal get() = File(root, "stade.db-wal")
    val shm get() = File(root, "stade.db-shm")

    fun seed(generation: Generation, withSidecars: Boolean) {
        root.mkdirs()
        meta.writeText(generation.meta)
        db.writeText(generation.db)
        onion.parentFile.mkdirs()
        onion.writeText(generation.onion)
        if (withSidecars) {
            wal.writeText("ORIGINAL-WAL")
            shm.writeText("ORIGINAL-SHM")
        }
    }

    fun contents(): List<String?> = listOf(meta, db, onion).map { if (it.isFile) it.readText() else null }

    fun leftovers(): List<String> = root.walkTopDown()
        .filter { file -> file.isFile && TRANSIENT_SUFFIXES.any { file.name.endsWith(it) } }
        .map { it.relativeTo(root).path }
        .toList()
}

class RestoreAtomicityTest {

    private fun newInstall(name: String): RestoreInstall =
        RestoreInstall(File(System.getProperty("java.io.tmpdir"), "stade-atomic-$name-${Random.nextLong().toULong()}"))

    private fun archive(): ByteArray {
        val source = newInstall("source")
        try {
            source.seed(RESTORED, withSidecars = false)
            val out = ByteArrayOutputStream()
            assertTrue(StadeBackup.export(out, PASSPHRASE.toCharArray(), source.targets), "fixture export")
            return out.toByteArray()
        } finally {
            source.root.deleteRecursively()
        }
    }

    private fun RestoreInstall.restore(bytes: ByteArray, probe: RestoreProbe = RestoreProbe { _, _ -> }): RestoreOutcome =
        StadeBackup.restore(
            ByteArrayInputStream(bytes), PASSPHRASE.toCharArray(), targets,
            File(File(root.parentFile, root.name + "-scratch").apply { mkdirs() }, "payload.tmp"), probe
        )

    private fun RestoreInstall.assertGeneration(expected: Generation, context: String) {
        assertEquals(listOf(expected.meta, expected.db, expected.onion), contents(), context)
    }

    private fun failAt(step: RestoreStep, name: String, failure: Throwable): RestoreProbe = RestoreProbe { reached, target ->
        if (reached == step && target.name == name) throw failure
    }

    private fun withInstall(name: String, block: (RestoreInstall) -> Unit) {
        val install = newInstall(name)
        try {
            block(install)
        } finally {
            install.root.deleteRecursively()
            File(install.root.parentFile, install.root.name + "-scratch").deleteRecursively()
        }
    }

    @Test
    fun aFailureAfterStagingKeepsTheCurrentGeneration() = withInstall("staged") { install ->
        install.seed(ORIGINAL, withSidecars = true)
        val outcome = install.restore(archive(), failAt(RestoreStep.Staged, "stade.db", IOException("injected")))
        assertEquals(RestoreOutcome.Failed(RestoreFailure.WriteFailed), outcome)
        install.assertGeneration(ORIGINAL, "a failure after staging must leave every file of the current generation")
        assertEquals("ORIGINAL-WAL", install.wal.readText())
        assertEquals(emptyList(), install.leftovers())
    }

    @Test
    fun aFailureWhileKeepingTheOldCopyLeavesNothingReplaced() = withInstall("preserve") { install ->
        install.seed(ORIGINAL, withSidecars = true)
        val outcome = install.restore(archive(), failAt(RestoreStep.Preserve, "stade.db", IOException("injected")))
        assertEquals(RestoreOutcome.Failed(RestoreFailure.WriteFailed), outcome)
        install.assertGeneration(ORIGINAL, "the vault key must not be replaced while the database could not be preserved")
        assertEquals("ORIGINAL-WAL", install.wal.readText())
        assertEquals(emptyList(), install.leftovers())
    }

    @Test
    fun aFailureWhileReplacingTheSecondFileRollsBackTheFirst() = withInstall("replace") { install ->
        install.seed(ORIGINAL, withSidecars = true)
        val outcome = install.restore(archive(), failAt(RestoreStep.Replace, "stade.db", IOException("injected")))
        assertEquals(RestoreOutcome.Failed(RestoreFailure.WriteFailed), outcome)
        install.assertGeneration(ORIGINAL, "a failed replacement must roll every file back to one generation")
        assertEquals("ORIGINAL-WAL", install.wal.readText())
        assertEquals(emptyList(), install.leftovers())
    }

    @Test
    fun aFailureAfterTheDatabaseChangedRollsBackTheOnionKeyAndTheDatabase() = withInstall("onion") { install ->
        install.seed(ORIGINAL, withSidecars = true)
        val outcome = install.restore(
            archive(), failAt(RestoreStep.Replace, "hs_ed25519_secret_key", IOException("injected"))
        )
        assertEquals(RestoreOutcome.Failed(RestoreFailure.WriteFailed), outcome)
        install.assertGeneration(ORIGINAL, "the onion identity and the database must never come from different restores")
        assertEquals(emptyList(), install.leftovers())
    }

    @Test
    fun noTargetIsEverMissingWhileTheRestoreRuns() = withInstall("present") { install ->
        install.seed(ORIGINAL, withSidecars = false)
        val missing = mutableListOf<String>()
        val outcome = install.restore(archive()) { step, _ ->
            listOf(install.meta, install.db, install.onion).filterNot { it.isFile }
                .forEach { missing.add("${it.name} at $step") }
        }
        assertTrue(outcome is RestoreOutcome.Restored, "$outcome")
        assertEquals(emptyList(), missing, "a target was absent while the restore was swapping it")
        install.assertGeneration(RESTORED, "the restore must land every file")
    }

    @Test
    fun aRollbackThatFailsIsReportedAndRecoveredOnTheNextStart() = withInstall("rollback") { install ->
        install.seed(ORIGINAL, withSidecars = true)
        val outcome = install.restore(archive()) { step, target ->
            if (step == RestoreStep.Replace && target.name == "stade.db") throw IOException("injected replace")
            if (step == RestoreStep.Rollback) throw IOException("injected rollback")
        }
        val failure = outcome as? RestoreOutcome.Failed ?: fail("expected a failure, got $outcome")
        assertEquals("RollbackIncomplete", failure.reason.name, "a rollback that did not finish must not look like an ordinary write failure")
        assertTrue(StadeBackup.recoverInterruptedRestore(install.targets), "recovery must finish the rollback")
        install.assertGeneration(ORIGINAL, "recovery must bring back the generation that was live before the restore")
        assertEquals("ORIGINAL-WAL", install.wal.readText())
        assertEquals(emptyList(), install.leftovers())
    }

    @Test
    fun aProcessDeathDuringReplacementIsRolledBackOnTheNextStart() = withInstall("death-replace") { install ->
        install.seed(ORIGINAL, withSidecars = true)
        assertFailsWith<SimulatedProcessDeath> {
            install.restore(archive(), failAt(RestoreStep.Replace, "stade.db", SimulatedProcessDeath()))
        }
        assertTrue(StadeBackup.recoverInterruptedRestore(install.targets), "recovery must succeed")
        install.assertGeneration(ORIGINAL, "an interrupted restore must come back as the generation that was live")
        assertEquals("ORIGINAL-WAL", install.wal.readText())
        assertEquals("ORIGINAL-SHM", install.shm.readText())
        assertEquals(emptyList(), install.leftovers())
    }

    @Test
    fun aProcessDeathAfterTheCommitKeepsTheRestoredGeneration() = withInstall("death-commit") { install ->
        install.seed(ORIGINAL, withSidecars = true)
        assertFailsWith<SimulatedProcessDeath> {
            install.restore(archive(), failAt(RestoreStep.Commit, "stade.db", SimulatedProcessDeath()))
        }
        assertTrue(StadeBackup.recoverInterruptedRestore(install.targets), "recovery must succeed")
        install.assertGeneration(RESTORED, "a committed restore must survive a process death")
        assertFalse(install.wal.exists(), "the old journal must not be paired with the restored database")
        assertFalse(install.shm.exists())
        assertEquals(emptyList(), install.leftovers())
    }

    @Test
    fun aRestoreAfterAnInterruptedOneFinishesTheRecoveryFirst() = withInstall("again") { install ->
        install.seed(ORIGINAL, withSidecars = true)
        assertFailsWith<SimulatedProcessDeath> {
            install.restore(archive(), failAt(RestoreStep.Replace, "hs_ed25519_secret_key", SimulatedProcessDeath()))
        }
        val outcome = install.restore(archive())
        assertTrue(outcome is RestoreOutcome.Restored, "$outcome")
        install.assertGeneration(RESTORED, "a repeated restore must land one whole generation")
        assertFalse(install.wal.exists())
        assertEquals(emptyList(), install.leftovers())
    }

    @Test
    fun repeatingASuccessfulRestoreIsSafe() = withInstall("repeat") { install ->
        install.seed(ORIGINAL, withSidecars = true)
        val bytes = archive()
        assertTrue(install.restore(bytes) is RestoreOutcome.Restored)
        assertTrue(install.restore(bytes) is RestoreOutcome.Restored)
        install.assertGeneration(RESTORED, "the second restore must leave the same generation")
        assertEquals(emptyList(), install.leftovers())
    }

    @Test
    fun runningOutOfSpaceWhileKeepingTheOldCopyLeavesTheInstallUntouched() = withInstall("space") { install ->
        install.seed(ORIGINAL, withSidecars = true)
        val outcome = install.restore(
            archive(), failAt(RestoreStep.Preserve, "stade.vault", IOException("No space left on device"))
        )
        assertEquals(RestoreOutcome.Failed(RestoreFailure.WriteFailed), outcome)
        install.assertGeneration(ORIGINAL, "a full disk must not cost the current generation")
        assertEquals(emptyList(), install.leftovers())
    }

    @Test
    fun aDamagedBackupNeverTouchesTheInstall() = withInstall("damaged") { install ->
        install.seed(ORIGINAL, withSidecars = true)
        val bytes = archive()
        val outcome = install.restore(bytes.copyOf(bytes.size / 2))
        assertTrue(outcome is RestoreOutcome.Failed && outcome.reason != RestoreFailure.WriteFailed, "$outcome")
        install.assertGeneration(ORIGINAL, "a half backup must not touch the install")
        assertEquals("ORIGINAL-WAL", install.wal.readText())
        assertEquals(emptyList(), install.leftovers())
    }

    @Test
    fun aTargetHeldOpenEndsInExactlyOneGeneration() = withInstall("held") { install ->
        install.seed(ORIGINAL, withSidecars = false)
        val outcome = FileInputStream(install.db).use { install.restore(archive()) }
        when (outcome) {
            is RestoreOutcome.Restored -> install.assertGeneration(RESTORED, "a restore that reports success must land every file")
            is RestoreOutcome.Failed -> install.assertGeneration(ORIGINAL, "a restore that reports failure must keep every file")
        }
        assertTrue(StadeBackup.recoverInterruptedRestore(install.targets))
        assertEquals(emptyList(), install.leftovers())
    }

    @Test
    fun aRestoredInstallKeepsItsFilesPrivate() = withInstall("private") { install ->
        install.seed(ORIGINAL, withSidecars = false)
        assertTrue(install.restore(archive()) is RestoreOutcome.Restored)
        install.assertGeneration(RESTORED, "the restore must land every file")
        listOf(install.meta, install.db, install.onion).forEach { file ->
            val view = Files.getFileAttributeView(file.toPath(), PosixFileAttributeView::class.java) ?: return@forEach
            val open = view.readAttributes().permissions().filter {
                it in setOf(
                    PosixFilePermission.GROUP_READ, PosixFilePermission.GROUP_WRITE,
                    PosixFilePermission.OTHERS_READ, PosixFilePermission.OTHERS_WRITE
                )
            }
            assertEquals(emptyList(), open, "${file.name} must stay owner only")
        }
    }

    @Test
    fun aCopyLeftByAnEarlierVersionIsNeverDiscarded() = withInstall("legacy") { install ->
        install.seed(ORIGINAL, withSidecars = false)
        install.db.delete()
        val legacy = File(install.root, "stade.db.prerestore")
        legacy.writeText("LEGACY-DB")
        assertTrue(StadeBackup.recoverInterruptedRestore(install.targets), "recovery must succeed")
        assertEquals("LEGACY-DB", install.db.readText(), "a database that only survives as an earlier aside copy must come back")

        val stale = File(install.root, "stade.vault.prerestore")
        stale.writeText("LEGACY-META")
        assertTrue(install.restore(archive()) is RestoreOutcome.Restored)
        assertEquals("LEGACY-META", stale.readText(), "an aside copy this version did not write must be kept")
    }
}

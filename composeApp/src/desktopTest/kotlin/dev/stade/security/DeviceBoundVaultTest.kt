package dev.stade.security

import java.nio.file.Files
import java.io.ByteArrayOutputStream
import dev.stade.backup.BackupTargets
import dev.stade.backup.RestoreOutcome
import dev.stade.backup.StadeBackup
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertContentEquals
import kotlin.test.assertTrue
import kotlin.test.assertFalse
import kotlin.test.assertIs

class DeviceBoundVaultTest {
    private fun binding(seed: Byte) = VaultKeyBinding { input, _ ->
        Mac.getInstance("HmacSHA256").apply {
            init(SecretKeySpec(ByteArray(32) { seed }, "HmacSHA256"))
        }.doFinal(input)
    }

    @Test
    fun protectedOnionRemainsPortableThroughBackupRestore() {
        val root = Files.createTempDirectory("stade-onion-backup").toFile()
        val key = "ED25519-V3:" + "A".repeat(86) + "=="
        fun protector(seed: Byte) = object : dev.stade.transport.tor.OnionKeyProtection {
            private val master = SecretKeySpec(ByteArray(32) { seed }, "AES")
            override fun seal(plaintext: ByteArray): ByteArray {
                val cipher = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(javax.crypto.Cipher.ENCRYPT_MODE, master)
                return cipher.iv + cipher.doFinal(plaintext)
            }
            override fun open(record: ByteArray): ByteArray {
                val cipher = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(javax.crypto.Cipher.DECRYPT_MODE, master, javax.crypto.spec.GCMParameterSpec(128, record, 0, 12))
                return cipher.doFinal(record, 12, record.size - 12)
            }
        }
        try {
            fun targets(label: String, seed: Byte): BackupTargets {
                val dir = root.resolve(label).apply { mkdirs() }
                return BackupTargets(dir.resolve("vault").path, dir.resolve("db").path,
                    dir.resolve("tor/onion.key").path, protector(seed))
            }
            val source = targets("source", 17)
            val destination = targets("destination", 19)
            java.io.File(source.vaultMetaPath).writeBytes(ByteArray(48) { 3 })
            java.io.File(source.databasePath).writeBytes(ByteArray(48) { 7 })
            val sourceFile = java.io.File(source.onionKeyPath).apply {
                checkNotNull(parentFile).mkdirs()
                writeText(key)
            }
            val passphrase = "synthetic portable onion passphrase".toCharArray()
            val output = ByteArrayOutputStream()
            assertTrue(StadeBackup.export(output, passphrase, source))
            assertFalse(sourceFile.readText() == key)
            assertIs<RestoreOutcome.Restored>(StadeBackup.restore(
                output.toByteArray().inputStream(), passphrase, destination, root.resolve("scratch")
            ))
            val destFile = java.io.File(destination.onionKeyPath)
            assertFalse(destFile.readText() == key)
            val restored = dev.stade.transport.tor.OnionKeyFile(destFile.toPath(), destination.onionKeyProtection)
            assertEquals(key, restored.read())
            val wrong = dev.stade.transport.tor.OnionKeyFile(destFile.toPath(), source.onionKeyProtection)
            kotlin.test.assertFailsWith<javax.crypto.AEADBadTagException> { wrong.read() }
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun desktopPolicyBlocksNewPinsWithoutLockingOutExistingVaults() {
        val root = Files.createTempDirectory("stade-desktop-policy").toFile()
        try {
            val fresh = FileVault(root, requireDeviceBindingForNewPins = true)
            assertFalse(fresh.isPinProvisioningAvailable())
            kotlin.test.assertFailsWith<IllegalStateException> { fresh.setup("246810") }
            assertFalse(fresh.isInitialized())
            val legacy = FileVault(root)
            legacy.setup("246810")
            val originalKey = legacy.databaseKey()
            legacy.flushAndClose()
            assertIs<UnlockOutcome.Success>(fresh.unlock("246810"))
            assertEquals(originalKey, fresh.databaseKey())
            assertFalse(fresh.changePassword("246810", "135790"))
            kotlin.test.assertFailsWith<IllegalStateException> { fresh.setDuressPin("135790") }
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun copiedPinVaultRequiresItsDeviceKey() {
        val root = Files.createTempDirectory("stade-bound-test").toFile()
        try {
            val source = root.resolve("source")
            val copy = root.resolve("copy")
            val created = FileVault(source, binding(4))
            created.setup("246810")
            val originalKey = created.databaseKey()
            created.flushAndClose()
            source.copyRecursively(copy)
            assertIs<UnlockOutcome.Error>(FileVault(copy).unlock("246810"))
            assertFalse(FileVault(copy, binding(5)).unlock("246810") is UnlockOutcome.Success)
            assertFalse(FileVault(copy, binding(4)).unlock("135790") is UnlockOutcome.Success)
            val reopened = FileVault(source, binding(4))
            assertIs<UnlockOutcome.Success>(reopened.unlock("246810"))
            assertEquals(originalKey, reopened.databaseKey())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun portableBackupRestoresTheSameDekUnderAnotherDeviceBinding() {
        val root = Files.createTempDirectory("stade-portable-bound").toFile()
        try {
            val source = root.resolve("source")
            val destination = root.resolve("destination")
            val vault = FileVault(source, binding(4))
            val restored = FileVault(destination, binding(5))
            val pin = "246810"
            vault.setup(pin)
            val databaseKey = vault.databaseKey()
            val syntheticDatabase = ByteArray(48) { 13 }
            source.resolve("stade.db").writeBytes(syntheticDatabase)
            val sourceTargets = BackupTargets(vault.metaPath(), vault.databasePath(), source.resolve("onion").path)
            val destinationTargets = BackupTargets(restored.metaPath(), restored.databasePath(), destination.resolve("onion").path)
            val passphrase = "synthetic archive protection".toCharArray()
            val output = ByteArrayOutputStream()
            assertFalse(StadeBackup.export(output, passphrase, sourceTargets))
            val portable = vault.preparePortableBackup(pin)
            assertTrue(StadeBackup.export(output, passphrase, sourceTargets, portable))
            assertIs<RestoreOutcome.Restored>(StadeBackup.restore(
                output.toByteArray().inputStream(), passphrase, destinationTargets, root.resolve("scratch")
            ))
            assertIs<UnlockOutcome.Success>(restored.unlock(pin))
            assertEquals(databaseKey, restored.databaseKey())
            assertContentEquals(syntheticDatabase, destination.resolve("stade.db").readBytes())
            assertEquals(3, destination.resolve("stade.vault").readBytes()[4].toInt())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun legacyUpgradePreservesDekAndFailedProvisionDoesNotReplaceMetadata() {
        val root = Files.createTempDirectory("stade-migrate-bound").toFile()
        try {
            val original = FileVault(root)
            original.setup("246810")
            val key = original.databaseKey()
            original.flushAndClose()
            val path = root.resolve("stade.vault")
            val before = path.readBytes()
            val unavailable = VaultKeyBinding { _, _ -> error("Synthetic provider unavailable") }
            assertIs<UnlockOutcome.Error>(FileVault(root, unavailable).unlock("246810"))
            assertEquals(before.toList(), path.readBytes().toList())
            val upgraded = FileVault(root, binding(4))
            assertIs<UnlockOutcome.Success>(upgraded.unlock("246810"))
            assertEquals(key, upgraded.databaseKey())
            assertEquals(3, path.readBytes()[4].toInt())
            upgraded.flushAndClose()
            assertIs<UnlockOutcome.Success>(FileVault(root, binding(4)).unlock("246810"))
        } finally {
            root.deleteRecursively()
        }
    }
}

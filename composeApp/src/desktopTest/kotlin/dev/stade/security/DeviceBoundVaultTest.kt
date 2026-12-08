package dev.stade.security

import java.nio.file.Files
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs

class DeviceBoundVaultTest {
    private fun binding(seed: Byte) = VaultKeyBinding { input, _ ->
        Mac.getInstance("HmacSHA256").apply {
            init(SecretKeySpec(ByteArray(32) { seed }, "HmacSHA256"))
        }.doFinal(input)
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

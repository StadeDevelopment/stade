package dev.stade.security

import dev.stade.testing.JvmTestLauncher
import dev.stade.transport.tor.PlatformKeyOnionProtection
import java.nio.file.Files
import java.nio.file.Path
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class PlatformBindingKeySourceTest {
    private fun fixture(): Triple<Path, Path, Path> {
        val root = Files.createTempDirectory("stade-binding-")
        val store = Files.createDirectories(root.resolve("store"))
        val script = if (JvmTestLauncher.isWindows) {
            JvmTestLauncher.create(root.toFile(), "secret-tool", FakeSecretTool::class.java, store.toString()).toPath()
        } else {
            shellSecretTool(root, store)
        }
        return Triple(root.resolve("data"), store, script)
    }

    private fun shellSecretTool(root: Path, store: Path): Path {
        val script = root.resolve("secret-tool")
        Files.writeString(
            script,
            """
            #!/bin/sh
            store='$store'
            [ -e "${'$'}store/unavailable" ] && exit 1
            command=${'$'}1
            [ ${'$'}# -gt 0 ] && shift
            [ "${'$'}command" = store ] && shift
            record="${'$'}store/${'$'}(printf '%s_' "${'$'}@" | tr -c 'A-Za-z0-9._-' '_')"
            case "${'$'}command" in
                store) cat > "${'$'}record" ;;
                lookup) [ -f "${'$'}record" ] && cat "${'$'}record" && echo ;;
                clear) rm -f "${'$'}record" ;;
                *) exit 2 ;;
            esac
            """.trimIndent() + "\n"
        )
        check(script.toFile().setExecutable(true, true)) { "the fake secret-tool must be executable" }
        return script
    }

    private fun records(store: Path) = Files.list(store).use { files -> files.filter { it.fileName.toString() != "unavailable" }.count() }

    @Test
    fun provisionedKeyReopensFromTheSameSlot() {
        val (data, store, script) = fixture()
        val source = SecretServiceBindingKeySource(data, PlatformBindingPurpose.VAULT, script)
        val created = source.load(provision = true)
        assertEquals(32, created.size)
        assertContentEquals(created, source.load(provision = false))
        assertContentEquals(created, SecretServiceBindingKeySource(data, PlatformBindingPurpose.VAULT, script).load(false))
        assertTrue(Files.isRegularFile(data.resolve("vault-binding.secret-service")))
        assertEquals(1L, records(store))
    }

    @Test
    fun missingKeyIsNotProvisionedWithoutConsent() {
        val (data, store, script) = fixture()
        assertFailsWith<IllegalStateException> {
            SecretServiceBindingKeySource(data, PlatformBindingPurpose.VAULT, script).load(provision = false)
        }
        assertFalse(Files.exists(data.resolve("vault-binding.secret-service")))
        assertEquals(0L, records(store))
    }

    @Test
    fun unavailableServiceNeverReplacesAnExistingKey() {
        val (data, store, script) = fixture()
        val source = SecretServiceBindingKeySource(data, PlatformBindingPurpose.ONION, script)
        val created = source.load(provision = true)
        Files.createFile(store.resolve("unavailable"))
        assertFailsWith<IllegalStateException> { source.load(provision = true) }
        Files.delete(store.resolve("unavailable"))
        assertContentEquals(created, source.load(provision = false))
        assertEquals(1L, records(store))
    }

    @Test
    fun oversizedLookupDoesNotReplaceTheSlot() {
        val (data, store, script) = fixture()
        val source = SecretServiceBindingKeySource(data, PlatformBindingPurpose.ONION, script)
        source.load(provision = true).fill(0)
        val slot = data.resolve("onion-binding.secret-service")
        val originalSlot = Files.readString(slot)
        val record = Files.list(store).use { it.findFirst().orElseThrow() }
        Files.writeString(record, "0".repeat(128))

        assertFailsWith<IllegalStateException> { source.load(provision = true) }
        assertEquals(originalSlot, Files.readString(slot))
        assertEquals(1L, records(store))
    }

    @Test
    fun failedProvisioningLeavesNoSlot() {
        val (data, store, script) = fixture()
        Files.createFile(store.resolve("unavailable"))
        assertFailsWith<IllegalStateException> {
            SecretServiceBindingKeySource(data, PlatformBindingPurpose.VAULT, script).load(provision = true)
        }
        assertFalse(Files.exists(data.resolve("vault-binding.secret-service")))
    }

    @Test
    fun deleteRemovesRecordAndSlot() {
        val (data, store, script) = fixture()
        val source = SecretServiceBindingKeySource(data, PlatformBindingPurpose.VAULT, script)
        source.load(provision = true)
        source.delete()
        assertEquals(0L, records(store))
        assertFalse(Files.exists(data.resolve("vault-binding.secret-service")))
        assertFailsWith<IllegalStateException> { source.load(provision = false) }
    }

    @Test
    fun purposesUseSeparateRecords() {
        val (data, store, script) = fixture()
        val vault = SecretServiceBindingKeySource(data, PlatformBindingPurpose.VAULT, script).load(true)
        val onion = SecretServiceBindingKeySource(data, PlatformBindingPurpose.ONION, script).load(true)
        assertFalse(vault.contentEquals(onion))
        assertEquals(2L, records(store))
    }

    @Test
    fun vaultBindingAndOnionSealingUseThePlatformKey() {
        val (data, _, script) = fixture()
        val binding = PlatformKeyVaultBinding(data, SecretServiceBindingKeySource(data, PlatformBindingPurpose.VAULT, script))
        val input = ByteArray(32) { it.toByte() }
        val bound = binding.bind(input, provision = true)
        assertContentEquals(bound, binding.bind(input, provision = false))
        binding.wipe()
        assertFailsWith<IllegalStateException> { binding.bind(input, provision = false) }

        val protection = PlatformKeyOnionProtection(
            SecretServiceBindingKeySource(data, PlatformBindingPurpose.ONION, script),
            "synthetic onion purpose".encodeToByteArray(),
        )
        val onion = "ED25519-V3:synthetic".encodeToByteArray()
        val sealed = protection.seal(onion)
        assertFalse(sealed.toList().windowed(onion.size).any { it == onion.toList() })
        assertContentEquals(onion, protection.open(sealed))
        val tampered = sealed.copyOf().also { it[it.size - 1] = (it[it.size - 1].toInt() xor 1).toByte() }
        assertFailsWith<javax.crypto.AEADBadTagException> { protection.open(tampered) }
        val other = PlatformKeyOnionProtection(
            SecretServiceBindingKeySource(data, PlatformBindingPurpose.ONION, script),
            "other purpose".encodeToByteArray(),
        )
        assertFailsWith<javax.crypto.AEADBadTagException> { other.open(sealed) }
    }
}

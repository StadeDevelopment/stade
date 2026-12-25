package dev.stade.security

import java.io.File
import java.nio.file.Files
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class DuressPinCollisionTest {
    private val root: File = Files.createTempDirectory("stade-duress").toFile()

    @AfterTest
    fun cleanUp() {
        root.deleteRecursively()
    }

    private fun vaultWithDuress(main: String, duress: String) = FileVault(root).apply {
        setup(main)
        setDuressPin(duress)
    }

    private val meta: ByteArray get() = root.resolve("stade.vault").readBytes()

    @Test
    fun changingThePinToTheDuressPinIsRefused() {
        val vault = vaultWithDuress("1234", "4321")
        val before = meta

        assertFalse(vault.changePassword("1234", "4321"))

        assertContentEquals(before, meta)
        val reopened = FileVault(root)
        assertTrue(reopened.isDuressPin("4321"))
        assertFalse(reopened.isDuressPin("1234"))
        assertTrue(reopened.unlock("1234") is UnlockOutcome.Success)
    }

    @Test
    fun aDuressPinEqualToTheMainPinIsRefused() {
        val vault = vaultWithDuress("1234", "4321")
        val before = meta

        assertFailsWith<IllegalArgumentException> { vault.setDuressPin("1234") }

        assertContentEquals(before, meta)
        val reopened = FileVault(root)
        assertFalse(reopened.isDuressPin("1234"))
        assertTrue(reopened.isDuressPin("4321"))
    }

    @Test
    fun aRefusedDuressPinDoesNotCountAsAFailedUnlock() {
        val vault = vaultWithDuress("1234", "4321")
        repeat(5) { vault.setDuressPin("987$it") }
        repeat(5) { assertFailsWith<IllegalArgumentException> { vault.setDuressPin("1234") } }
        assertEquals(0, FileVault(root).failedAttempts())
        assertEquals(0L, FileVault(root).lockoutUntilMillis())
    }

    @Test
    fun changingToAnUnrelatedPinKeepsTheDuressPin() {
        val vault = vaultWithDuress("1234", "4321")
        assertTrue(vault.changePassword("1234", "5678"))
        val reopened = FileVault(root)
        assertTrue(reopened.isDuressPin("4321"))
        assertFalse(reopened.isDuressPin("5678"))
        assertTrue(reopened.unlock("5678") is UnlockOutcome.Success)
        assertTrue(reopened.hasDuressPin())
    }

    @Test
    fun aRemovedDuressPinCanBecomeTheMainPin() {
        val vault = vaultWithDuress("1234", "4321")
        vault.clearDuressPin()
        assertTrue(vault.changePassword("1234", "4321"))
        val reopened = FileVault(root)
        assertFalse(reopened.isDuressPin("4321"))
        assertTrue(reopened.unlock("4321") is UnlockOutcome.Success)
    }

    @Test
    fun theRemovalNoticeStaysUntilANewDuressPinIsSet() {
        val vault = FileVault(root).apply { setup("1234") }
        val noticing = object : Vault by vault {
            var pending = true
            override fun consumeRemovedDuressPin() = pending.also { pending = false }
        }
        val driver = app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver("jdbc:sqlite::memory:")
        dev.stade.db.StadeDb.Schema.create(driver)
        val secrets = SecretStore(dev.stade.db.StadeDb(driver), dev.stade.crypto.platformCrypto(), noticing)
        assertTrue(secrets.wasDuressPinRemoved())
        assertTrue(secrets.wasDuressPinRemoved())
        vault.setDuressPin("4321")
        assertFalse(secrets.wasDuressPinRemoved())
        vault.clearDuressPin()
        assertFalse(secrets.wasDuressPinRemoved())
        driver.close()
    }
}

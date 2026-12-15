package dev.stade.db

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlCursor
import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

private const val FOLLOW_UP_DB_KEY = "5555555555555555555555555555555555555555555555555555555555555555"
private const val PREVIOUS_RELEASE_VERSION = 5L

class FollowUpMigrationTest {
    private fun tempDbFile(): File = File.createTempFile("stade-follow-up-", ".db").also { it.delete() }

    private fun raw(file: File): SqlDriver =
        JdbcSqliteDriver(encryptedJdbcUrl(file.absolutePath), encryptedJdbcProperties(FOLLOW_UP_DB_KEY))

    private fun single(driver: SqlDriver, sql: String): Long =
        driver.executeQuery(null, sql, { cursor: SqlCursor ->
            QueryResult.Value(if (cursor.next().value) cursor.getLong(0) ?: 0L else 0L)
        }, 0).value

    private fun text(driver: SqlDriver, sql: String): String? =
        driver.executeQuery(null, sql, { cursor: SqlCursor ->
            QueryResult.Value(if (cursor.next().value) cursor.getString(0) else null)
        }, 0).value

    private fun hasFollowUpTable(driver: SqlDriver): Boolean =
        runCatching { single(driver, "SELECT COUNT(*) FROM PendingFollowUp") }.isSuccess

    private fun previousRelease(file: File, extra: (SqlDriver) -> Unit = {}) {
        val seed = raw(file)
        try {
            StadeDb.Schema.create(seed)
            seed.execute(null, "DROP INDEX IF EXISTS idxPendingFollowUpOwner", 0)
            seed.execute(null, "DROP TABLE IF EXISTS PendingFollowUp", 0)
            seed.execute(
                null,
                "INSERT INTO LocalIdentity(id, nickname, publicKey, privateKey, handshakePublicKey, handshakePrivateKey, " +
                    "mlkemPublicKey, mlkemPrivateKey, mldsaPublicKey, mldsaPrivateKey, createdAt) VALUES " +
                    "('owner', 'synthetic', x'0102', x'0304', x'0506', x'0708', x'090a', x'0b0c', x'0d0e', x'0f10', 1)",
                0
            )
            seed.execute(
                null,
                "INSERT INTO Contact(id, ownerId, nickname, publicKey, handshakePublicKey, mlkemPublicKey, mldsaPublicKey, " +
                    "rootKey, createdAt) VALUES ('peer', 'owner', 'synthetic peer', x'11', x'12', x'13', x'14', x'15', 1)",
                0
            )
            seed.execute(null, "INSERT INTO Message(id, contactId, direction, body, timestamp) VALUES ('m1', 'peer', 'IN', 'synthetic body', 2)", 0)
            extra(seed)
            seed.execute(null, "PRAGMA user_version = $PREVIOUS_RELEASE_VERSION", 0)
        } finally {
            seed.close()
        }
    }

    private fun assertPreserved(driver: SqlDriver) {
        assertEquals(1L, single(driver, "SELECT COUNT(*) FROM Contact"))
        assertEquals("synthetic body", text(driver, "SELECT body FROM Message WHERE id = 'm1'"))
        assertEquals("0304", text(driver, "SELECT hex(privateKey) FROM LocalIdentity WHERE id = 'owner'"))
        assertEquals("0F10", text(driver, "SELECT hex(mldsaPrivateKey) FROM LocalIdentity WHERE id = 'owner'"))
        assertEquals("15", text(driver, "SELECT hex(rootKey) FROM Contact WHERE id = 'peer'"))
    }

    @Test
    fun theFollowUpQueueIsSchemaVersionSix() {
        assertEquals(PREVIOUS_RELEASE_VERSION + 1, StadeDb.Schema.version)
    }

    @Test
    fun aFreshInstallHasTheFollowUpQueue() {
        val file = tempDbFile()
        val driver = DriverFactory().create(file.absolutePath, FOLLOW_UP_DB_KEY)
        try {
            assertTrue(hasFollowUpTable(driver))
            assertEquals(StadeDb.Schema.version, single(driver, "PRAGMA user_version"))
        } finally {
            driver.close()
            file.delete()
        }
    }

    @Test
    fun aPreviousReleaseDatabaseUpgradesWithoutLosingData() {
        val file = tempDbFile()
        previousRelease(file)
        val check = raw(file)
        try {
            assertFalse(hasFollowUpTable(check))
        } finally {
            check.close()
        }
        val driver = DriverFactory().create(file.absolutePath, FOLLOW_UP_DB_KEY)
        try {
            assertTrue(hasFollowUpTable(driver))
            assertEquals(StadeDb.Schema.version, single(driver, "PRAGMA user_version"))
            assertPreserved(driver)
        } finally {
            driver.close()
            file.delete()
        }
    }

    @Test
    fun aValidationDatabaseWithPendingDeliveryStateUpgrades() {
        val file = tempDbFile()
        previousRelease(file) { seed ->
            seed.execute(null, "INSERT INTO Outbox(id, contactId, messageId, payload, createdAt) VALUES ('o1', 'peer', 'm2', x'aa', 3)", 0)
            seed.execute(null, "INSERT INTO ProcessedEnvelope(messageId, contactId, processedAt) VALUES ('m1', 'peer', 2)", 0)
        }
        val driver = DriverFactory().create(file.absolutePath, FOLLOW_UP_DB_KEY)
        try {
            assertTrue(hasFollowUpTable(driver))
            assertPreserved(driver)
            assertEquals(1L, single(driver, "SELECT COUNT(*) FROM Outbox WHERE messageId = 'm2'"))
            assertEquals(1L, single(driver, "SELECT COUNT(*) FROM ProcessedEnvelope WHERE messageId = 'm1'"))
        } finally {
            driver.close()
            file.delete()
        }
    }

    @Test
    fun anInterruptedUpgradeCompletesOnTheNextOpen() {
        val file = tempDbFile()
        previousRelease(file) { seed ->
            seed.execute(
                null,
                "CREATE TABLE PendingFollowUp (id TEXT NOT NULL PRIMARY KEY, ownerId TEXT NOT NULL, kind TEXT NOT NULL, " +
                    "sourceContactId TEXT NOT NULL, envelopeId TEXT NOT NULL, targetContactId TEXT NOT NULL, groupId TEXT, " +
                    "messageId TEXT NOT NULL, timestamp INTEGER NOT NULL, body BLOB NOT NULL, createdAt INTEGER NOT NULL)",
                0
            )
        }
        val driver = DriverFactory().create(file.absolutePath, FOLLOW_UP_DB_KEY)
        try {
            assertEquals(StadeDb.Schema.version, single(driver, "PRAGMA user_version"))
            assertTrue(hasFollowUpTable(driver))
            assertPreserved(driver)
        } finally {
            driver.close()
            file.delete()
        }
    }

    @Test
    fun aFailedUpgradeKeepsTheDataAndTheOldVersion() {
        val file = tempDbFile()
        previousRelease(file) { seed ->
            seed.execute(null, "CREATE TABLE PendingFollowUp (unexpected TEXT)", 0)
        }
        assertFailsWith<DatabaseSchemaException> { DriverFactory().create(file.absolutePath, FOLLOW_UP_DB_KEY) }
        val check = raw(file)
        try {
            assertEquals(PREVIOUS_RELEASE_VERSION, single(check, "PRAGMA user_version"))
            assertPreserved(check)
        } finally {
            check.close()
            file.delete()
        }
    }

    @Test
    fun reopeningAnUpgradedDatabaseChangesNothing() {
        val file = tempDbFile()
        previousRelease(file)
        DriverFactory().create(file.absolutePath, FOLLOW_UP_DB_KEY).close()
        val driver = DriverFactory().create(file.absolutePath, FOLLOW_UP_DB_KEY)
        try {
            assertEquals(StadeDb.Schema.version, single(driver, "PRAGMA user_version"))
            assertTrue(hasFollowUpTable(driver))
            assertPreserved(driver)
        } finally {
            driver.close()
            file.delete()
        }
    }
}

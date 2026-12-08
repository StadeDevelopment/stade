package dev.stade.db

import java.io.File
import java.nio.file.Files
import java.sql.DriverManager
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class SqlCipherProbeTest {

    private fun withDir(body: (File) -> Unit) {
        val dir = Files.createTempDirectory("cipher-probe").toFile()
        try {
            body(dir)
        } finally {
            dir.deleteRecursively()
        }
    }

    private fun write(path: String, key: String, value: String) {
        DriverManager.getConnection(encryptedJdbcUrl(path), encryptedJdbcProperties(key)).use { c ->
            c.createStatement().use { st ->
                st.execute("CREATE TABLE IF NOT EXISTS t(v TEXT)")
                st.execute("INSERT INTO t VALUES('$value')")
            }
        }
    }

    private fun readBack(path: String, key: String): String? =
        DriverManager.getConnection(encryptedJdbcUrl(path), encryptedJdbcProperties(key)).use { c ->
            c.createStatement().use { st ->
                st.executeQuery("SELECT v FROM t LIMIT 1").use { rs ->
                    if (rs.next()) rs.getString(1) else null
                }
            }
        }

    @Test
    fun theDatabaseFileIsNotReadableWithoutTheKey() = withDir { dir ->
        val db = File(dir, "stade.db")
        write(db.absolutePath, "1111111111111111111111111111111111111111111111111111111111111111", "UNIQUE-CIPHER-MARKER")

        val raw = db.readBytes()
        assertFalse(
            raw.decodeToString().contains("UNIQUE-CIPHER-MARKER"),
            "the row must not be readable in the file on disk"
        )
        assertFalse(
            raw.copyOfRange(0, 16).decodeToString().startsWith("SQLite format 3"),
            "the file must not even announce itself as a plain database"
        )
        assertTrue(raw.isNotEmpty())
    }

    @Test
    fun theRightKeyOpensItAgain() = withDir { dir ->
        val db = File(dir, "stade.db")
        write(db.absolutePath, "1111111111111111111111111111111111111111111111111111111111111111", "carried")

        assertEquals("carried", readBack(db.absolutePath, "1111111111111111111111111111111111111111111111111111111111111111"))
    }

    @Test
    fun theWrongKeyIsRefused() = withDir { dir ->
        val db = File(dir, "stade.db")
        write(db.absolutePath, "1111111111111111111111111111111111111111111111111111111111111111", "secret")

        val outcome = runCatching { readBack(db.absolutePath, "2222222222222222222222222222222222222222222222222222222222222222") }

        assertTrue(
            outcome.isFailure || outcome.getOrNull() == null,
            "a wrong key must not yield the contents"
        )
    }

    @Test
    fun databaseUrlsAndWrongKeyErrorsDoNotContainTheKey() = withDir { dir ->
        val path = File(dir, "stade.db").absolutePath
        write(path, "1".repeat(64), "synthetic")
        val wrongKey = "2".repeat(64)
        assertFalse(encryptedJdbcUrl(path).contains(wrongKey))
        val failure = runCatching { readBack(path, wrongKey) }.exceptionOrNull()
        assertTrue(failure != null)
        assertFalse(failure.stackTraceToString().contains(wrongKey))
    }

    @Test
    fun aPlainDatabaseIsNotMistakenForAnEncryptedOne() = withDir { dir ->
        val db = File(dir, "plain.db")
        DriverManager.getConnection("jdbc:sqlite:${db.absolutePath}").use { c ->
            c.createStatement().use { it.execute("CREATE TABLE t(v TEXT)") }
        }

        val outcome = runCatching {
            DriverManager.getConnection(encryptedJdbcUrl(db.absolutePath), encryptedJdbcProperties("3".repeat(64))).use { c ->
                c.createStatement().use { it.executeQuery("SELECT count(*) FROM t").close() }
            }
        }
        assertTrue(outcome.isFailure, "an existing plaintext database must not silently open as encrypted")
    }
}

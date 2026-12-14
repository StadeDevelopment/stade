package dev.stade.db

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread
import kotlin.coroutines.cancellation.CancellationException
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

private const val SYNTHETIC_KEY = "3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c"

class SessionBoundDriverTest {
    private val directory: File = Files.createTempDirectory("session-bound-driver").toFile()

    @AfterTest
    fun cleanUp() {
        directory.deleteRecursively()
    }

    private class CountingClose(private val delegate: JdbcSqliteDriver) {
        val closes = AtomicInteger()
        fun close() {
            closes.incrementAndGet()
            delegate.close()
        }
    }

    private fun encryptedDriver(): JdbcSqliteDriver =
        DriverFactory().create(File(directory, "stade.db").absolutePath, SYNTHETIC_KEY) as JdbcSqliteDriver

    private fun countKv(driver: app.cash.sqldelight.db.SqlDriver): Long =
        driver.executeQuery(null, "SELECT count(*) FROM KeyValue", { cursor ->
            cursor.next()
            QueryResult.Value(cursor.getLong(0)!!)
        }, 0).value

    @Test
    fun aClosedSessionRefusesQueriesInsteadOfReopeningTheDatabase() {
        val gate = SessionGate()
        val driver = SessionBoundDriver(encryptedDriver(), gate)
        StadeDb(driver).stadeDbQueries.putKv("synthetic", "value".encodeToByteArray())
        assertEquals(1L, countKv(driver))
        driver.close()
        assertTrue(gate.isClosed)
        val refused = assertFailsWith<DatabaseSessionClosedException> { countKv(driver) }
        assertTrue(refused is CancellationException)
        assertFailsWith<DatabaseSessionClosedException> {
            StadeDb(driver).stadeDbQueries.putKv("late", "write".encodeToByteArray())
        }
        val reopened = encryptedDriver()
        assertEquals(1L, countKv(reopened))
        reopened.close()
    }

    @Test
    fun anInFlightQueryFinishesBeforeTheDatabaseIsReleased() {
        val gate = SessionGate()
        val raw = encryptedDriver()
        val counting = CountingClose(raw)
        val driver = SessionBoundDriver(raw, gate)
        StadeDb(driver).stadeDbQueries.putKv("synthetic", "value".encodeToByteArray())
        val insideQuery = CountDownLatch(1)
        val finishQuery = CountDownLatch(1)
        val queryResult = AtomicReference<Any?>()
        val reader = thread(name = "synthetic-preview-query") {
            queryResult.set(runCatching {
                driver.executeQuery(null, "SELECT count(*) FROM KeyValue", { cursor ->
                    insideQuery.countDown()
                    finishQuery.await(5, TimeUnit.SECONDS)
                    cursor.next()
                    QueryResult.Value(cursor.getLong(0)!!)
                }, 0).value
            }.getOrElse { it })
        }
        assertTrue(insideQuery.await(5, TimeUnit.SECONDS))
        val closer = thread(name = "synthetic-lock") { gate.close { counting.close() } }
        closer.join(300)
        assertTrue(closer.isAlive)
        assertEquals(0, counting.closes.get())
        assertTrue(gate.isClosed)
        assertFailsWith<DatabaseSessionClosedException> { countKv(driver) }
        finishQuery.countDown()
        reader.join(5_000)
        closer.join(5_000)
        assertFalse(closer.isAlive)
        assertEquals(1L, queryResult.get())
        assertEquals(1, counting.closes.get())
    }

    @Test
    fun closingTwiceReleasesTheDatabaseOnce() {
        val gate = SessionGate()
        val counting = CountingClose(encryptedDriver())
        gate.close { counting.close() }
        gate.close { counting.close() }
        assertEquals(1, counting.closes.get())
    }

    @Test
    fun aGuardedReadReturnsTheClosedValueWithoutRunningTheQuery() {
        val gate = SessionGate()
        val runs = AtomicInteger()
        assertEquals("open", gate.withOpenSession({ "closed" }) { runs.incrementAndGet(); "open" })
        gate.close { }
        assertEquals("closed", gate.withOpenSession({ "closed" }) { runs.incrementAndGet(); "open" })
        assertEquals(1, runs.get())
    }

    @Test
    fun closingFromInsideAQueryOnTheSameThreadDoesNotDeadlock() {
        val gate = SessionGate()
        val counting = CountingClose(encryptedDriver())
        val finished = AtomicReference(false)
        val worker = thread(name = "synthetic-nested-close") {
            gate.withOpenSession({ Unit }) { gate.close { counting.close() } }
            finished.set(true)
        }
        worker.join(5_000)
        assertTrue(finished.get())
        assertEquals(1, counting.closes.get())
        assertTrue(gate.isClosed)
    }

    @Test
    fun aFailedReleaseIsReportedAndTheSessionStaysClosed() {
        val gate = SessionGate()
        assertEquals(SessionReleaseOutcome.OPEN, gate.releaseOutcome)
        val failure = runCatching { gate.close { throw IllegalStateException("synthetic close failure") } }
        assertTrue(failure.exceptionOrNull() is IllegalStateException)
        assertEquals(SessionReleaseOutcome.RELEASE_FAILED, gate.releaseOutcome)
        assertEquals("closed", gate.withOpenSession({ "closed" }) { "open" })
    }

    @Test
    fun aLockFromInsideAQueryIsReportedPendingUntilTheQueryLeaves() {
        val gate = SessionGate()
        val counting = CountingClose(encryptedDriver())
        gate.withOpenSession({ Unit }) {
            gate.close { counting.close() }
            assertEquals(SessionReleaseOutcome.PENDING_ACTIVE_HOLDERS, gate.releaseOutcome)
            assertEquals(0, counting.closes.get())
        }
        assertEquals(SessionReleaseOutcome.RELEASED, gate.releaseOutcome)
        assertEquals(1, counting.closes.get())
    }
}

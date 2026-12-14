package dev.stade.db

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlDriver
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

private const val LIFETIME_KEY = "4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d"

class SessionLifetimeTest {
    private val directory: File = Files.createTempDirectory("session-lifetime").toFile()

    @AfterTest
    fun cleanUp() {
        directory.deleteRecursively()
    }

    private fun rawDriver(): SqlDriver = DriverFactory().create(File(directory, "stade.db").absolutePath, LIFETIME_KEY)

    private class Session(val raw: SqlDriver) {
        val gate = SessionGate()
        val releases = AtomicInteger()
        val driver = SessionBoundDriver(object : SqlDriver by raw {
            override fun close() {
                releases.incrementAndGet()
                raw.close()
            }
        }, gate)
        val db = StadeDb(driver)
    }

    private fun countKv(driver: SqlDriver): Long =
        driver.executeQuery(null, "SELECT count(*) FROM KeyValue", { cursor ->
            cursor.next()
            QueryResult.Value(cursor.getLong(0)!!)
        }, 0).value

    private fun storedKeys(): Set<String> {
        val reopened = rawDriver()
        try {
            return reopened.executeQuery(null, "SELECT key FROM KeyValue", { cursor ->
                val keys = mutableSetOf<String>()
                while (cursor.next().value) keys += cursor.getString(0)!!
                QueryResult.Value(keys)
            }, 0).value
        } finally {
            reopened.close()
        }
    }

    private fun awaitBlocked(worker: Thread) {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
        while (worker.state != Thread.State.WAITING && worker.state != Thread.State.TIMED_WAITING) {
            assertTrue(worker.isAlive && System.nanoTime() < deadline, "the closer never started waiting")
            Thread.onSpinWait()
        }
    }

    private fun value(text: String) = text.encodeToByteArray()

    @Test
    fun closingFromInsideOneQueryKeepsTheOtherActiveQueryAliveAndRefusesNewReaders() {
        val session = Session(rawDriver())
        session.db.stadeDbQueries.putKv("seed", value("v"))
        val aInside = CountDownLatch(1)
        val bInside = CountDownLatch(1)
        val aClosed = CountDownLatch(1)
        val bProceed = CountDownLatch(1)
        val bResult = AtomicReference<Any?>()
        val aResult = AtomicReference<Any?>()
        val a = thread(name = "synthetic-query-a") {
            aResult.set(runCatching {
                session.gate.withOpenSession({ "closed" }) {
                    aInside.countDown()
                    assertTrue(bInside.await(5, TimeUnit.SECONDS))
                    session.driver.close()
                    aClosed.countDown()
                    "a-done"
                }
            }.getOrElse { it })
        }
        val b = thread(name = "synthetic-query-b") {
            bResult.set(runCatching {
                session.gate.withOpenSession({ -1L }) {
                    bInside.countDown()
                    assertTrue(bProceed.await(5, TimeUnit.SECONDS))
                    countKv(session.driver)
                }
            }.getOrElse { it })
        }
        assertTrue(aInside.await(5, TimeUnit.SECONDS))
        assertTrue(aClosed.await(5, TimeUnit.SECONDS))
        a.join(5_000)
        assertFalse(a.isAlive)
        assertEquals("a-done", aResult.get())
        assertTrue(session.gate.isClosed)
        assertEquals(0, session.releases.get(), "the driver was released while another query was still running")
        val newReader = AtomicReference<Any?>()
        val c = thread(name = "synthetic-new-reader") {
            newReader.set(session.gate.withOpenSession({ "refused" }) { "admitted" })
        }
        c.join(5_000)
        assertFalse(c.isAlive)
        assertEquals("refused", newReader.get())
        bProceed.countDown()
        b.join(5_000)
        assertFalse(b.isAlive)
        assertEquals(1L, bResult.get())
        assertEquals(1, session.releases.get())
    }

    @Test
    fun closingDuringATransactionWaitsForItsCommitAndKeepsItAtomic() {
        val session = Session(rawDriver())
        val inTransaction = CountDownLatch(1)
        val proceed = CountDownLatch(1)
        val failure = AtomicReference<Throwable?>()
        val writer = thread(name = "synthetic-transaction") {
            runCatching {
                session.db.stadeDbQueries.transaction {
                    session.db.stadeDbQueries.putKv("first", value("1"))
                    inTransaction.countDown()
                    assertTrue(proceed.await(5, TimeUnit.SECONDS))
                    session.db.stadeDbQueries.putKv("second", value("2"))
                }
            }.onFailure { failure.set(it) }
        }
        assertTrue(inTransaction.await(5, TimeUnit.SECONDS))
        val closer = thread(name = "synthetic-lock") { session.driver.close() }
        awaitBlocked(closer)
        assertEquals(0, session.releases.get())
        proceed.countDown()
        writer.join(5_000)
        closer.join(5_000)
        assertFalse(closer.isAlive)
        assertNull(failure.get())
        assertEquals(1, session.releases.get())
        assertEquals(setOf("first", "second"), storedKeys())
    }

    @Test
    fun aNestedTransactionCompletesAsOneUnitAcrossALock() {
        val session = Session(rawDriver())
        val inTransaction = CountDownLatch(1)
        val proceed = CountDownLatch(1)
        val failure = AtomicReference<Throwable?>()
        val writer = thread(name = "synthetic-nested-transaction") {
            runCatching {
                session.db.stadeDbQueries.transaction {
                    session.db.stadeDbQueries.putKv("outer", value("1"))
                    session.db.stadeDbQueries.transaction {
                        session.db.stadeDbQueries.putKv("inner", value("2"))
                    }
                    inTransaction.countDown()
                    assertTrue(proceed.await(5, TimeUnit.SECONDS))
                    session.db.stadeDbQueries.putKv("tail", value("3"))
                }
            }.onFailure { failure.set(it) }
        }
        assertTrue(inTransaction.await(5, TimeUnit.SECONDS))
        val closer = thread(name = "synthetic-lock") { session.driver.close() }
        awaitBlocked(closer)
        assertEquals(0, session.releases.get())
        proceed.countDown()
        writer.join(5_000)
        closer.join(5_000)
        assertNull(failure.get())
        assertEquals(1, session.releases.get())
        assertEquals(setOf("outer", "inner", "tail"), storedKeys())
    }

    @Test
    fun aFailedTransactionRollsBackAndStillLetsTheLockFinish() {
        val session = Session(rawDriver())
        val inTransaction = CountDownLatch(1)
        val proceed = CountDownLatch(1)
        val failure = AtomicReference<Throwable?>()
        val writer = thread(name = "synthetic-failing-transaction") {
            runCatching {
                session.db.stadeDbQueries.transaction {
                    session.db.stadeDbQueries.putKv("doomed", value("1"))
                    inTransaction.countDown()
                    assertTrue(proceed.await(5, TimeUnit.SECONDS))
                    throw IllegalStateException("synthetic failure")
                }
            }.onFailure { failure.set(it) }
        }
        assertTrue(inTransaction.await(5, TimeUnit.SECONDS))
        val closer = thread(name = "synthetic-lock") { session.driver.close() }
        awaitBlocked(closer)
        proceed.countDown()
        writer.join(5_000)
        closer.join(5_000)
        assertFalse(closer.isAlive)
        assertTrue(failure.get() is IllegalStateException)
        assertEquals(1, session.releases.get())
        assertEquals(emptySet(), storedKeys())
    }

    @Test
    fun anExplicitRollbackDuringALockDiscardsTheTransaction() {
        val session = Session(rawDriver())
        val inTransaction = CountDownLatch(1)
        val proceed = CountDownLatch(1)
        val failure = AtomicReference<Throwable?>()
        val writer = thread(name = "synthetic-rollback") {
            runCatching {
                session.db.stadeDbQueries.transaction {
                    session.db.stadeDbQueries.putKv("discarded", value("1"))
                    inTransaction.countDown()
                    assertTrue(proceed.await(5, TimeUnit.SECONDS))
                    rollback()
                }
            }.onFailure { failure.set(it) }
        }
        assertTrue(inTransaction.await(5, TimeUnit.SECONDS))
        val closer = thread(name = "synthetic-lock") { session.driver.close() }
        awaitBlocked(closer)
        proceed.countDown()
        writer.join(5_000)
        closer.join(5_000)
        assertFalse(closer.isAlive)
        assertNull(failure.get())
        assertEquals(1, session.releases.get())
        assertEquals(emptySet(), storedKeys())
    }

    @Test
    fun aLockRequestedInsideATransactionTakesEffectAfterItsCommit() {
        val session = Session(rawDriver())
        val failure = AtomicReference<Throwable?>()
        val writer = thread(name = "synthetic-self-lock") {
            runCatching {
                session.db.stadeDbQueries.transaction {
                    session.db.stadeDbQueries.putKv("before", value("1"))
                    session.driver.close()
                    session.db.stadeDbQueries.putKv("after", value("2"))
                }
            }.onFailure { failure.set(it) }
        }
        writer.join(5_000)
        assertFalse(writer.isAlive)
        assertNull(failure.get())
        assertTrue(session.gate.isClosed)
        assertEquals(1, session.releases.get())
        assertEquals(setOf("before", "after"), storedKeys())
    }

    @Test
    fun anOldSessionsTransactionCannotWriteIntoTheNextSession() {
        val old = Session(rawDriver())
        old.db.stadeDbQueries.putKv("old-committed", value("1"))
        old.driver.close()
        val oldWrite = runCatching { old.db.stadeDbQueries.transaction { old.db.stadeDbQueries.putKv("old-late", value("2")) } }
        assertTrue(oldWrite.exceptionOrNull() is DatabaseSessionClosedException)
        val next = Session(rawDriver())
        next.db.stadeDbQueries.putKv("new", value("3"))
        assertEquals(2L, countKv(next.driver))
        next.driver.close()
        assertEquals(setOf("old-committed", "new"), storedKeys())
    }
}

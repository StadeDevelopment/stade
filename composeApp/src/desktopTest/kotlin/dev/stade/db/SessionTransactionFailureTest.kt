package dev.stade.db

import app.cash.sqldelight.Transacter
import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue

class SessionTransactionFailureTest {
    private enum class Fault { BEGIN, COMMIT, ROLLBACK, REGISTER_COMMIT, REGISTER_ROLLBACK, RELEASE, NONE }

    private class Failure(val fault: Fault) : IllegalStateException(fault.name)

    private class SyntheticDriver(
        val fault: Fault,
        private val raw: SqlDriver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY)
    ) : SqlDriver by raw {
        var ends = mutableListOf<Boolean>()
        var closes = 0
        private var current: Transacter.Transaction? = null

        init {
            raw.execute(null, "CREATE TABLE KeyValue (key TEXT PRIMARY KEY, value BLOB NOT NULL)", 0)
        }

        override fun currentTransaction(): Transacter.Transaction? = current

        override fun newTransaction(): QueryResult<Transacter.Transaction> {
            if (fault == Fault.BEGIN) throw Failure(fault)
            val tx = object : Transacter.Transaction() {
                override val enclosingTransaction: Transacter.Transaction? = null

                override fun afterCommit(function: () -> Unit) {
                    if (fault == Fault.REGISTER_COMMIT) throw Failure(fault)
                    super.afterCommit(function)
                }

                override fun afterRollback(function: () -> Unit) {
                    if (fault == Fault.REGISTER_ROLLBACK) throw Failure(fault)
                    super.afterRollback(function)
                }

                override fun endTransaction(successful: Boolean): QueryResult<Unit> {
                    ends.add(successful)
                    if (fault == if (successful) Fault.COMMIT else Fault.ROLLBACK) throw Failure(fault)
                    current = null
                    return QueryResult.Value(Unit)
                }
            }
            current = tx
            return QueryResult.Value(tx)
        }

        override fun close() {
            closes++
            raw.close()
            if (fault == Fault.RELEASE) throw Failure(fault)
        }
    }

    private class Session(fault: Fault) {
        val raw = SyntheticDriver(fault)
        val gate = SessionGate()
        val driver = SessionBoundDriver(raw, gate)
        val db = driver.database()
    }

    private fun assertRetired(session: Session) {
        val queries = session.db.stadeDbQueries
        val cached = queries.getKv("synthetic")
        assertFailsWith<DatabaseSessionClosedException> { cached.executeAsOneOrNull() }
        assertFailsWith<DatabaseSessionClosedException> { queries.putKv("late", byteArrayOf(1)) }
        assertFailsWith<DatabaseSessionClosedException> { session.db.transaction {} }
        val other = AtomicReference<Throwable?>()
        val reader = thread {
            other.set(runCatching { cached.executeAsOneOrNull() }.exceptionOrNull())
        }
        reader.join(5000)
        assertFalse(reader.isAlive)
        assertIs<DatabaseSessionClosedException>(other.get())
        assertEquals(1, session.raw.closes)
    }

    @Test
    fun anEndFailureOnCommitNeverLeavesAReentrantReader() {
        val session = Session(Fault.COMMIT)
        val failure = assertFailsWith<Failure> {
            session.db.transaction {
                session.driver.close()
                assertEquals(SessionReleaseOutcome.PENDING_ACTIVE_HOLDERS, session.gate.releaseOutcome)
            }
        }
        assertEquals(Fault.COMMIT, failure.fault)
        assertEquals(listOf(true), session.raw.ends)
        assertRetired(session)
        assertEquals(SessionReleaseOutcome.RELEASED, session.gate.releaseOutcome)
    }

    @Test
    fun rollbackFailureQuarantinesTheOldDriverBeforeTheNextSession() {
        val old = Session(Fault.ROLLBACK)
        val failure = assertFailsWith<Failure> {
            old.db.transactionWithResult<Int> { rollback(3) }
        }
        assertEquals(Fault.ROLLBACK, failure.fault)
        assertEquals(listOf(false), old.raw.ends)
        val next = Session(Fault.NONE)
        try {
            assertRetired(old)
            next.db.transaction { next.db.stadeDbQueries.putKv("next", byteArrayOf(2)) }
            assertNull(next.db.stadeDbQueries.getKv("late").executeAsOneOrNull())
            assertEquals(2.toByte(), next.db.stadeDbQueries.getKv("next").executeAsOne().single())
        } finally {
            next.driver.close()
        }
    }

    @Test
    fun beginFailureNeverLeaksTheTransactionScope() {
        val session = Session(Fault.BEGIN)
        assertEquals(Fault.BEGIN, assertFailsWith<Failure> { session.db.transaction {} }.fault)
        session.driver.close()
        assertRetired(session)
        assertTrue(session.raw.ends.isEmpty())
    }

    @Test
    fun aHookRegistrationFailureRollsBackAndReleasesTheScope() {
        for (fault in listOf(Fault.REGISTER_COMMIT, Fault.REGISTER_ROLLBACK)) {
            val session = Session(fault)
            val failure = assertFailsWith<Failure> {
                session.db.transaction {
                    if (fault == Fault.REGISTER_COMMIT) afterCommit {} else afterRollback {}
                }
            }
            assertEquals(fault, failure.fault)
            session.driver.close()
            assertEquals(listOf(false), session.raw.ends)
            assertRetired(session)
        }
    }

    @Test
    fun aDeferredReleaseFailureIsVisibleAndNeverRetries() {
        val session = Session(Fault.RELEASE)
        val failure = assertFailsWith<Failure> {
            session.db.transaction {
                session.driver.close()
                assertEquals(SessionReleaseOutcome.PENDING_ACTIVE_HOLDERS, session.gate.releaseOutcome)
            }
        }
        assertEquals(Fault.RELEASE, failure.fault)
        session.driver.close()
        assertEquals(SessionReleaseOutcome.RELEASE_FAILED, session.gate.releaseOutcome)
        assertRetired(session)
    }

    @Test
    fun aCallbackCannotStartAFreshWriteAfterTheLock() {
        val session = Session(Fault.NONE)
        var observed = false
        session.db.transaction {
            afterCommit {
                assertFailsWith<DatabaseSessionClosedException> {
                    session.db.stadeDbQueries.putKv("late", byteArrayOf(1))
                }
                observed = true
            }
            session.driver.close()
        }
        assertTrue(observed)
        assertRetired(session)
    }

    @Test
    fun aGeneratedTransactionCannotAcquireAnUnscopedHolder() {
        val session = Session(Fault.NONE)
        assertFailsWith<IllegalStateException> { session.db.stadeDbQueries.transaction {} }
        assertTrue(session.raw.ends.isEmpty())
        session.driver.close()
        assertFailsWith<DatabaseSessionClosedException> { session.db.stadeDbQueries.transaction {} }
        assertRetired(session)
    }

    @Test
    fun aCapturedTransactionReceiverCannotReopenTheRetiredDriver() {
        val session = Session(Fault.NONE)
        lateinit var receiver: app.cash.sqldelight.TransactionWithoutReturn
        session.db.transaction { receiver = this }
        session.driver.close()
        assertFailsWith<DatabaseSessionClosedException> { receiver.transaction {} }
        assertEquals(listOf(true), session.raw.ends)
        assertRetired(session)
    }
}

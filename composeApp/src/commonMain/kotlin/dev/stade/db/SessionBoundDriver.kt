package dev.stade.db

import app.cash.sqldelight.Query
import app.cash.sqldelight.Transacter
import app.cash.sqldelight.TransacterImpl
import app.cash.sqldelight.TransactionWithReturn
import app.cash.sqldelight.TransactionWithoutReturn
import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlCursor
import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.db.SqlPreparedStatement
import kotlin.coroutines.cancellation.CancellationException

class DatabaseSessionClosedException : CancellationException("the database session is closed")

class SessionValue<T>(val value: T)

enum class SessionReleaseOutcome { OPEN, PENDING_ACTIVE_HOLDERS, RELEASED, RELEASE_FAILED }

expect class SessionGate() {
    val isClosed: Boolean
    val releaseOutcome: SessionReleaseOutcome
    fun beginClose(): Boolean
    fun <T> withOpenSession(whenClosed: () -> T, block: () -> T): T
    internal fun seal()
    internal val startingTransaction: Boolean
    internal val inTransactionBody: Boolean
    internal fun <T> withStatement(write: Boolean, block: () -> T): T
    internal fun <T> withTransactionBody(block: () -> T): T
    internal fun <T> withTransaction(wipe: Boolean, block: () -> T): T
    internal fun abort(release: () -> Unit)
    fun close(release: () -> Unit)
}

private const val CLAIM_WRITE = "DELETE FROM KeyValue WHERE 0"

class SessionBoundDriver(
    private val delegate: SqlDriver,
    private val gate: SessionGate,
    private val onTransactionFailure: () -> Unit = {}
) : SqlDriver {
    private val sessionDatabase = SessionDatabase()

    internal fun database(): StadeDb = sessionDatabase

    internal fun wipeTransaction(body: () -> Unit) = sessionDatabase.wipe(body)

    private inner class SessionDatabase : TransacterImpl(this@SessionBoundDriver), StadeDb {
        override val stadeDbQueries = StadeDbQueries(this@SessionBoundDriver)

        override fun transaction(noEnclosing: Boolean, body: TransactionWithoutReturn.() -> Unit) =
            scopedTransaction<Unit>(noEnclosing, false) { invokeBody ->
                super<TransacterImpl>.transaction(noEnclosing) { invokeBody { body() } }
            }

        override fun <R> transactionWithResult(noEnclosing: Boolean, bodyWithReturn: TransactionWithReturn<R>.() -> R): R =
            scopedTransaction<R>(noEnclosing, false) { invokeBody ->
                super<TransacterImpl>.transactionWithResult<R>(noEnclosing) { invokeBody { bodyWithReturn() } }
            }

        fun wipe(body: () -> Unit) =
            scopedTransaction<Unit>(true, true) { invokeBody ->
                super<TransacterImpl>.transaction(true) { invokeBody(body) }
            }
    }

    private fun <R> scopedTransaction(
        noEnclosing: Boolean,
        wipe: Boolean,
        transaction: ((() -> R) -> R) -> R
    ): R = gate.withTransaction(wipe) {
        check(!noEnclosing || delegate.currentTransaction() == null) { "Already in a transaction" }
        val outermost = delegate.currentTransaction() == null
        var bodyFailure: Throwable? = null
        try {
            transaction { runBody ->
                try {
                    gate.withTransactionBody {
                        if (outermost) delegate.execute(null, CLAIM_WRITE, 0)
                        runBody()
                    }
                } catch (failure: Throwable) {
                    bodyFailure = failure
                    throw failure
                }
            }
        } catch (failure: Throwable) {
            if (failure !== bodyFailure) {
                gate.abort { delegate.close() }
                onTransactionFailure()
            }
            throw failure
        }
    }

    override fun <R> executeQuery(
        identifier: Int?,
        sql: String,
        mapper: (SqlCursor) -> QueryResult<R>,
        parameters: Int,
        binders: (SqlPreparedStatement.() -> Unit)?
    ): QueryResult<R> = gate.withStatement(false) {
        delegate.executeQuery(identifier, sql, mapper, parameters, binders)
    }

    override fun execute(
        identifier: Int?,
        sql: String,
        parameters: Int,
        binders: (SqlPreparedStatement.() -> Unit)?
    ): QueryResult<Long> = gate.withStatement(true) {
        delegate.execute(identifier, sql, parameters, binders)
    }

    override fun newTransaction(): QueryResult<Transacter.Transaction> {
        if (gate.startingTransaction) return delegate.newTransaction()
        if (gate.isClosed) throw DatabaseSessionClosedException()
        error("Transactions require the session database")
    }

    override fun currentTransaction(): Transacter.Transaction? =
        if (gate.inTransactionBody) delegate.currentTransaction() else null

    override fun addListener(vararg queryKeys: String, listener: Query.Listener) =
        delegate.addListener(*queryKeys, listener = listener)

    override fun removeListener(vararg queryKeys: String, listener: Query.Listener) =
        delegate.removeListener(*queryKeys, listener = listener)

    override fun notifyListeners(vararg queryKeys: String) = delegate.notifyListeners(*queryKeys)

    override fun close() = gate.close { delegate.close() }
}

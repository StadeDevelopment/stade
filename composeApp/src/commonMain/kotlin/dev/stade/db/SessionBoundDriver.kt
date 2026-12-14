package dev.stade.db

import app.cash.sqldelight.Query
import app.cash.sqldelight.Transacter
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
    fun hold(): (() -> Unit)?
    fun close(release: () -> Unit)
}

class SessionBoundDriver(private val delegate: SqlDriver, private val gate: SessionGate) : SqlDriver {
    private fun <T> requireOpen(block: () -> T): T =
        gate.withOpenSession({ throw DatabaseSessionClosedException() }, block)

    override fun <R> executeQuery(
        identifier: Int?,
        sql: String,
        mapper: (SqlCursor) -> QueryResult<R>,
        parameters: Int,
        binders: (SqlPreparedStatement.() -> Unit)?
    ): QueryResult<R> = requireOpen { delegate.executeQuery(identifier, sql, mapper, parameters, binders) }

    override fun execute(
        identifier: Int?,
        sql: String,
        parameters: Int,
        binders: (SqlPreparedStatement.() -> Unit)?
    ): QueryResult<Long> = requireOpen { delegate.execute(identifier, sql, parameters, binders) }

    override fun newTransaction(): QueryResult<Transacter.Transaction> {
        val releaseHold = gate.hold() ?: throw DatabaseSessionClosedException()
        val started = try {
            delegate.newTransaction()
        } catch (failure: Throwable) {
            releaseHold()
            throw failure
        }
        val transaction = started.value
        transaction.afterCommit(releaseHold)
        transaction.afterRollback(releaseHold)
        return started
    }

    override fun currentTransaction(): Transacter.Transaction? = delegate.currentTransaction()

    override fun addListener(vararg queryKeys: String, listener: Query.Listener) =
        delegate.addListener(*queryKeys, listener = listener)

    override fun removeListener(vararg queryKeys: String, listener: Query.Listener) =
        delegate.removeListener(*queryKeys, listener = listener)

    override fun notifyListeners(vararg queryKeys: String) = delegate.notifyListeners(*queryKeys)

    override fun close() = gate.close { delegate.close() }
}

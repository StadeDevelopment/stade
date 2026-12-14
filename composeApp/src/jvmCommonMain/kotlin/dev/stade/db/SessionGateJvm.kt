package dev.stade.db

import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.locks.ReentrantReadWriteLock

actual class SessionGate actual constructor() {
    private val lock = ReentrantReadWriteLock()
    private val closing = AtomicBoolean(false)
    private enum class Phase { STARTING, BODY, ENDING }
    private val transaction = ThreadLocal<Phase>()
    @Volatile private var admissionClosed = false
    @Volatile private var closed = false
    @Volatile private var aborted = false
    @Volatile private var pendingRelease: (() -> Unit)? = null
    @Volatile private var outcome = SessionReleaseOutcome.OPEN
    private var released = false

    actual val isClosed: Boolean get() = admissionClosed || closed

    actual val releaseOutcome: SessionReleaseOutcome get() = outcome

    internal actual fun seal() {
        admissionClosed = true
    }

    actual fun beginClose(): Boolean {
        seal()
        return closing.compareAndSet(false, true)
    }

    internal actual fun abort(release: () -> Unit) {
        aborted = true
        close(release)
    }

    actual fun <T> withOpenSession(whenClosed: () -> T, block: () -> T): T {
        if (!enter()) return whenClosed()
        return held(block)
    }

    internal actual val startingTransaction: Boolean get() = transaction.get() == Phase.STARTING
    internal actual val inTransactionBody: Boolean get() = transaction.get() == Phase.BODY

    internal actual fun <T> withStatement(write: Boolean, block: () -> T): T {
        val continuing = inTransactionBody || (!write && transaction.get() == null)
        if (!enter(continuing)) throw DatabaseSessionClosedException()
        return held(block)
    }

    internal actual fun <T> withTransaction(wipe: Boolean, block: () -> T): T {
        if (!enter(wipe = wipe)) throw DatabaseSessionClosedException()
        return held {
            val outer = transaction.get()
            transaction.set(Phase.STARTING)
            try {
                block()
            } finally {
                if (outer == null) transaction.remove() else transaction.set(outer)
            }
        }
    }

    internal actual fun <T> withTransactionBody(block: () -> T): T {
        check(startingTransaction)
        transaction.set(Phase.BODY)
        try {
            return block()
        } finally {
            transaction.set(Phase.ENDING)
        }
    }

    private fun <T> held(block: () -> T): T {
        var primary: Throwable? = null
        try {
            return block()
        } catch (failure: Throwable) {
            primary = failure
            throw failure
        } finally {
            try {
                leave()
            } catch (failure: Throwable) {
                if (primary == null) throw failure
                primary.addSuppressed(failure)
            }
        }
    }

    actual fun close(release: () -> Unit) {
        closed = true
        if (pendingRelease == null) pendingRelease = release
        if (lock.readHoldCount > 0) {
            markPending()
            return
        }
        val write = lock.writeLock()
        val acquired = try {
            write.tryLock(RELEASE_WAIT_SECONDS, TimeUnit.SECONDS)
        } catch (failure: InterruptedException) {
            markPending()
            releaseIfIdle()
            Thread.currentThread().interrupt()
            throw failure
        }
        if (!acquired) {
            markPending()
            return
        }
        try {
            releaseOnce()
        } finally {
            write.unlock()
        }
    }

    private fun enter(continuing: Boolean = false, wipe: Boolean = false): Boolean {
        if (aborted) return false
        val read = lock.readLock()
        if (continuing && lock.readHoldCount > 0) {
            read.lock()
            return true
        }
        fun refused() = aborted || closed || if (wipe) !closing.get() else admissionClosed
        if (refused()) return false
        read.lock()
        if (refused()) {
            read.unlock()
            releaseIfIdle()
            return false
        }
        return true
    }

    private fun leave() {
        lock.readLock().unlock()
        if (closed) releaseIfIdle()
    }

    private fun releaseIfIdle() {
        if (pendingRelease == null || lock.readLockCount > 0) return
        val write = lock.writeLock()
        if (!write.tryLock()) return
        try {
            releaseOnce()
        } finally {
            write.unlock()
        }
    }

    @Synchronized
    private fun markPending() {
        if (!released) outcome = SessionReleaseOutcome.PENDING_ACTIVE_HOLDERS
    }

    @Synchronized
    private fun releaseOnce() {
        if (released) return
        val release = pendingRelease ?: return
        released = true
        try {
            release()
            outcome = SessionReleaseOutcome.RELEASED
        } catch (failure: Throwable) {
            outcome = SessionReleaseOutcome.RELEASE_FAILED
            throw failure
        }
    }

    private companion object {
        const val RELEASE_WAIT_SECONDS = 10L
    }
}

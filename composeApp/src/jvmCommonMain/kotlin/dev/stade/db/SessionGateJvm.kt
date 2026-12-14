package dev.stade.db

import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.locks.ReentrantReadWriteLock

actual class SessionGate actual constructor() {
    private val lock = ReentrantReadWriteLock()
    private val closing = AtomicBoolean(false)
    @Volatile private var closed = false
    @Volatile private var pendingRelease: (() -> Unit)? = null
    @Volatile private var outcome = SessionReleaseOutcome.OPEN
    private var released = false

    actual val isClosed: Boolean get() = closed

    actual val releaseOutcome: SessionReleaseOutcome get() = outcome

    actual fun beginClose(): Boolean = closing.compareAndSet(false, true)

    actual fun <T> withOpenSession(whenClosed: () -> T, block: () -> T): T {
        if (!enter()) return whenClosed()
        try {
            return block()
        } finally {
            leave()
        }
    }

    actual fun hold(): (() -> Unit)? {
        if (!enter()) return null
        val once = AtomicBoolean(false)
        return { if (once.compareAndSet(false, true)) leave() }
    }

    actual fun close(release: () -> Unit) {
        closed = true
        if (pendingRelease == null) pendingRelease = release
        if (lock.readHoldCount > 0) {
            markPending()
            return
        }
        val write = lock.writeLock()
        if (!write.tryLock(RELEASE_WAIT_SECONDS, TimeUnit.SECONDS)) {
            markPending()
            return
        }
        try {
            releaseOnce()
        } finally {
            write.unlock()
        }
    }

    private fun enter(): Boolean {
        val read = lock.readLock()
        if (lock.readHoldCount > 0) {
            read.lock()
            return true
        }
        if (closed) return false
        read.lock()
        if (closed) {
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

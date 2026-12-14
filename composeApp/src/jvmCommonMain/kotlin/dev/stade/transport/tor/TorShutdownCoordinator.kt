package dev.stade.transport.tor

import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

class TorShutdownCoordinator(
    private val mutex: Mutex,
    private val scope: CoroutineScope,
    private val stopRuntimeLocked: () -> Job?,
    private val publishStopped: () -> Unit,
    private val publishStopFailed: (Throwable) -> Unit = {},
    private val onTransition: (String) -> Unit = {}
) {
    internal class ArmedShutdown(val generation: Long) {
        val state = AtomicInteger(ARMED)
        lateinit var timer: Job
    }

    private val generation = AtomicLong()
    private val pending = AtomicReference<ArmedShutdown?>(null)
    private val publication = Any()

    fun schedule(delayMillis: Long) {
        val armed: ArmedShutdown
        val superseded: ArmedShutdown?
        synchronized(publication) {
            armed = ArmedShutdown(generation.incrementAndGet())
            armed.timer = scope.launch(start = CoroutineStart.LAZY) {
                try {
                    delay(delayMillis)
                    onTransition("TOR_SHUTDOWN_GRACE_EXPIRED")
                    mutex.withLock { fireLocked(armed) }
                } finally {
                    pending.compareAndSet(armed, null)
                }
            }
            superseded = pending.getAndSet(armed)
        }
        if (superseded != null && superseded.state.compareAndSet(ARMED, CANCELLED)) superseded.timer.cancel()
        armed.timer.start()
        onTransition("TOR_SHUTDOWN_SCHEDULED")
    }

    fun cancel() {
        val armed = synchronized(publication) {
            generation.incrementAndGet()
            pending.getAndSet(null)
        } ?: return
        if (armed.state.compareAndSet(ARMED, CANCELLED)) {
            armed.timer.cancel()
            onTransition("TOR_SHUTDOWN_CANCELLED")
        }
    }

    internal suspend fun fireLocked(armed: ArmedShutdown) {
        if (generation.get() != armed.generation) return
        if (!armed.state.compareAndSet(ARMED, COMMITTED)) return
        onTransition("TOR_SHUTDOWN")
        stopAndPublishLocked()
    }

    suspend fun shutdownLocked() {
        cancel()
        onTransition("TOR_SHUTDOWN")
        stopAndPublishLocked()?.let { throw it }
    }

    suspend fun invalidate() {
        mutex.withLock { invalidateLocked() }
    }

    suspend fun invalidateLocked() {
        cancel()
        onTransition("TOR_INVALIDATE")
        stopAndPublishLocked()?.let { throw it }
    }

    suspend fun invalidateIfDead(isAlive: () -> Boolean): Boolean = mutex.withLock {
        if (isAlive()) return@withLock false
        invalidateLocked()
        true
    }

    private suspend fun stopAndPublishLocked(): Throwable? {
        val runtime = try {
            stopRuntimeLocked()
        } catch (failure: Throwable) {
            onTransition("TOR_SHUTDOWN_FAILED")
            publishStopFailed(failure)
            return failure
        }
        try {
            kotlinx.coroutines.withContext(kotlinx.coroutines.NonCancellable) { runtime?.join() }
        } finally {
            publishStopped()
        }
        return null
    }

    internal fun pendingArmedForTest(): ArmedShutdown? = pending.get()

    internal fun pendingTimerForTest(): Job? = pending.get()?.timer

    private companion object {
        const val ARMED = 0
        const val COMMITTED = 1
        const val CANCELLED = 2
    }
}

package dev.stade.transport

import dev.stade.transport.tor.TorShutdownCoordinator
import java.util.concurrent.CyclicBarrier
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlin.concurrent.thread
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

@OptIn(ExperimentalCoroutinesApi::class)
class TorShutdownCoordinatorInterleavingTest {
    private class InterleavingTor(scope: CoroutineScope) {
        val mutex = Mutex()
        var alive = true
        var status = "Ready"
        var stops = 0
        val events = mutableListOf<String>()
        var onScheduledTrace: (() -> Unit)? = null
        var duringStop: () -> Unit = {}
        lateinit var coordinator: TorShutdownCoordinator

        init {
            coordinator = TorShutdownCoordinator(
                mutex = mutex,
                scope = scope,
                stopRuntimeLocked = {
                    duringStop()
                    if (alive) stops++
                    alive = false
                    null
                },
                publishStopped = { status = "Idle" },
                onTransition = { name ->
                    events += name
                    if (name == "TOR_SHUTDOWN_SCHEDULED") {
                        val hook = onScheduledTrace
                        onScheduledTrace = null
                        hook?.invoke()
                    }
                }
            )
        }

        fun count(event: String) = events.count { it == event }
    }

    @Test
    fun scheduleInterleavedInsideScheduleKeepsExactlyOneLiveTimer() = runTest {
        val tor = InterleavingTor(backgroundScope)
        tor.onScheduledTrace = { tor.coordinator.schedule(GRACE_MS) }
        tor.coordinator.schedule(GRACE_MS)
        settle()
        assertEquals(1, tor.stops)
        assertEquals("Idle", tor.status)
    }

    @Test
    fun cancelInterleavedInsideScheduleLeavesNoStaleArmedTimer() = runTest {
        val tor = InterleavingTor(backgroundScope)
        tor.onScheduledTrace = { tor.coordinator.cancel() }
        tor.coordinator.schedule(GRACE_MS)
        assertNull(tor.coordinator.pendingArmedForTest())
        assertEquals(1, tor.count("TOR_SHUTDOWN_CANCELLED"))
        settle()
        assertEquals(0, tor.stops)
        assertEquals("Ready", tor.status)
    }

    @Test
    fun schedulingDuringACommittedShutdownDoesNotInterruptIt() = runTest {
        val tor = InterleavingTor(backgroundScope)
        var committedTimer: Job? = null
        tor.duringStop = {
            tor.duringStop = {}
            committedTimer = tor.coordinator.pendingTimerForTest()
            tor.coordinator.schedule(GRACE_MS)
        }
        tor.coordinator.schedule(GRACE_MS)
        advanceTimeBy(GRACE_MS + 1)
        assertFalse(committedTimer!!.isCancelled)
        assertEquals(1, tor.stops)
        assertEquals("Idle", tor.status)
        settle()
        assertEquals(1, tor.stops)
    }

    @Test
    fun concurrentScheduleAndCancelNeverLeaveAnArmedTimerThatCannotFire() {
        val violations = AtomicInteger()
        repeat(STRESS_ROUNDS) {
            val scope = CoroutineScope(SupervisorJob())
            val tor = InterleavingTor(scope)
            val barrier = CyclicBarrier(2)
            val scheduler = thread {
                barrier.await()
                tor.coordinator.schedule(ONE_HOUR_MS)
            }
            val canceller = thread {
                barrier.await()
                tor.coordinator.cancel()
            }
            scheduler.join()
            canceller.join()
            val pending = tor.coordinator.pendingArmedForTest()
            if (pending != null && pending.state.get() == ARMED_STATE) {
                runBlocking { tor.mutex.withLock { tor.coordinator.fireLocked(pending) } }
                if (tor.stops != 1) violations.incrementAndGet()
            }
            scope.cancel()
        }
        assertEquals(0, violations.get())
    }

    @Test
    fun concurrentSchedulesAlwaysLeaveTheLatestTimerAbleToFire() {
        val violations = AtomicInteger()
        repeat(STRESS_ROUNDS) {
            val scope = CoroutineScope(SupervisorJob())
            val tor = InterleavingTor(scope)
            val barrier = CyclicBarrier(2)
            val first = thread {
                barrier.await()
                tor.coordinator.schedule(ONE_HOUR_MS)
            }
            val second = thread {
                barrier.await()
                tor.coordinator.schedule(ONE_HOUR_MS)
            }
            first.join()
            second.join()
            val pending = tor.coordinator.pendingArmedForTest()
            if (pending == null || pending.state.get() != ARMED_STATE) {
                violations.incrementAndGet()
            } else {
                runBlocking { tor.mutex.withLock { tor.coordinator.fireLocked(pending) } }
                if (tor.stops != 1) violations.incrementAndGet()
            }
            assertTrue(scope.coroutineContext[Job]!!.isActive)
            scope.cancel()
        }
        assertEquals(0, violations.get())
    }

    private fun TestScope.settle() {
        advanceTimeBy(GRACE_MS * 2)
        runCurrent()
    }

    private companion object {
        const val GRACE_MS = 300_000L
        const val ONE_HOUR_MS = 3_600_000L
        const val STRESS_ROUNDS = 2_000
        const val ARMED_STATE = 0
    }
}

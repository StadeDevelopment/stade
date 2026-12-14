package dev.stade.transport

import dev.stade.transport.tor.TorShutdownCoordinator
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

@OptIn(ExperimentalCoroutinesApi::class)
class TorShutdownCoordinatorTest {
    private class FakeTor(private val scope: TestScope) {
        val mutex = Mutex()
        var alive = true
        var status = "Ready"
        var starts = 0
        var stops = 0
        val events = mutableListOf<String>()
        val stopTimes = mutableListOf<Long>()
        var duringStop: () -> Unit = {}
        var runtimeJob: Job? = null

        var sleepMillis = 0L
        val coordinator = TorShutdownCoordinator(
            mutex = mutex,
            scope = scope.backgroundScope,
            nowMillis = { scope.testScheduler.currentTime + sleepMillis },
            stopRuntimeLocked = ::stopRuntime,
            publishStopped = ::publishStopped,
            onTransition = { name -> events += name }
        )

        private fun stopRuntime(): Job? {
            duringStop()
            val job = runtimeJob
            runtimeJob = null
            if (alive) {
                stops++
                stopTimes += scope.testScheduler.currentTime
            }
            alive = false
            job?.cancel()
            return job
        }

        private fun publishStopped() {
            assertFalse(alive, "Idle must only be published after the process stopped")
            status = "Idle"
        }

        suspend fun unlock() {
            mutex.withLock {
                coordinator.onResumeLocked()
                if (!alive) {
                    alive = true
                    starts++
                    status = "Ready"
                }
            }
        }

        fun count(event: String) = events.count { it == event }

        fun assertStatusMatchesProcess() {
            assertEquals(if (alive) "Ready" else "Idle", status)
        }
    }

    @Test
    fun overdueUnlockAfterSleepCannotReuseTheWarmProcess() = runTest {
        val tor = FakeTor(this)
        tor.coordinator.schedule(GRACE_MS)
        tor.sleepMillis = GRACE_MS + 1
        tor.unlock()
        advanceTimeBy(GRACE_MS + 1)
        assertEquals(1, tor.stops)
        assertEquals(1, tor.starts)
        tor.assertStatusMatchesProcess()
    }

    @Test
    fun wakeCallbackAndDelayedTimerStopAtMostOnce() = runTest {
        val tor = FakeTor(this)
        tor.coordinator.schedule(GRACE_MS)
        tor.sleepMillis = GRACE_MS - 1
        tor.coordinator.checkDeadline()
        runCurrent()
        assertEquals(0, tor.stops)
        tor.sleepMillis++
        repeat(2) { tor.coordinator.checkDeadline() }
        runCurrent()
        assertEquals(1, tor.stops)
        tor.unlock()
        advanceTimeBy(GRACE_MS + 1)
        assertEquals(1, tor.stops)
        tor.assertStatusMatchesProcess()
    }

    @Test
    fun unlockOneMillisecondBeforeGraceKeepsTorRunning() = runTest {
        val tor = FakeTor(this)
        tor.coordinator.schedule(GRACE_MS)
        advanceTimeBy(GRACE_MS - 1)
        tor.unlock()
        settle()
        assertEquals(0, tor.stops)
        assertEquals(0, tor.starts)
        assertEquals(1, tor.count("TOR_SHUTDOWN_CANCELLED"))
        assertEquals(0, tor.count("TOR_SHUTDOWN_GRACE_EXPIRED"))
        tor.assertStatusMatchesProcess()
    }

    @Test
    fun unlockAtGraceBoundaryBeforeTimerRunsForcesRestart() = runTest {
        val tor = FakeTor(this)
        tor.coordinator.schedule(GRACE_MS)
        advanceTimeBy(GRACE_MS)
        tor.unlock()
        runCurrent()
        settle()
        assertEquals(1, tor.stops)
        assertEquals(1, tor.starts)
        assertEquals(1, tor.count("TOR_SHUTDOWN_CANCELLED"))
        tor.assertStatusMatchesProcess()
    }

    @Test
    fun unlockAtGraceBoundaryAfterTimerRunsCompletesShutdownThenRestarts() = runTest {
        val tor = FakeTor(this)
        tor.coordinator.schedule(GRACE_MS)
        advanceTimeBy(GRACE_MS)
        runCurrent()
        assertEquals(1, tor.stops)
        tor.assertStatusMatchesProcess()
        tor.unlock()
        settle()
        assertEquals(1, tor.starts)
        assertEquals(0, tor.count("TOR_SHUTDOWN_CANCELLED"))
        tor.assertStatusMatchesProcess()
    }

    @Test
    fun unlockAfterGraceColdStartsWithoutCancelledEvent() = runTest {
        val tor = FakeTor(this)
        tor.coordinator.schedule(GRACE_MS)
        advanceTimeBy(GRACE_MS + 1)
        assertEquals(1, tor.stops)
        assertEquals("Idle", tor.status)
        tor.unlock()
        settle()
        assertEquals(1, tor.starts)
        assertEquals(0, tor.count("TOR_SHUTDOWN_CANCELLED"))
        tor.assertStatusMatchesProcess()
    }

    @Test
    fun graceExpiryAloneDoesNotProveShutdown() = runTest {
        val tor = FakeTor(this)
        tor.coordinator.schedule(GRACE_MS)
        tor.mutex.lock()
        advanceTimeBy(GRACE_MS + 1)
        assertEquals(1, tor.count("TOR_SHUTDOWN_GRACE_EXPIRED"))
        tor.coordinator.cancel()
        tor.mutex.unlock()
        settle()
        assertEquals(0, tor.stops)
        assertEquals(0, tor.count("TOR_SHUTDOWN"))
        assertEquals(1, tor.count("TOR_SHUTDOWN_CANCELLED"))
        tor.assertStatusMatchesProcess()
    }

    @Test
    fun unlockDuringShutdownLetsShutdownFinishAndRestartsOnce() = runTest {
        val tor = FakeTor(this)
        var unlockJob: Job? = null
        tor.duringStop = {
            tor.duringStop = {}
            unlockJob = launch { tor.unlock() }
        }
        tor.coordinator.schedule(GRACE_MS)
        advanceTimeBy(GRACE_MS + 1)
        settle()
        assertTrue(unlockJob!!.isCompleted)
        assertEquals(1, tor.stops)
        assertEquals(1, tor.starts)
        assertEquals(0, tor.count("TOR_SHUTDOWN_CANCELLED"))
        tor.assertStatusMatchesProcess()
    }

    @Test
    fun unlockAfterRuntimeStoppedButBeforeStatusUpdateWaitsForIdle() = runTest {
        val tor = FakeTor(this)
        val runtimeDrained = CompletableDeferred<Unit>()
        tor.runtimeJob = launch { withContext(NonCancellable) { runtimeDrained.await() } }
        tor.coordinator.schedule(GRACE_MS)
        advanceTimeBy(GRACE_MS + 1)
        assertFalse(tor.alive)
        assertEquals("Ready", tor.status)
        val unlockJob = launch { tor.unlock() }
        runCurrent()
        assertFalse(unlockJob.isCompleted)
        assertEquals(0, tor.starts)
        runtimeDrained.complete(Unit)
        settle()
        assertTrue(unlockJob.isCompleted)
        assertEquals(1, tor.stops)
        assertEquals(1, tor.starts)
        tor.assertStatusMatchesProcess()
    }

    @Test
    fun cancellationOfCommittedShutdownStillPublishesIdle() = runTest {
        val tor = FakeTor(this)
        tor.runtimeJob = launch { CompletableDeferred<Unit>().await() }
        tor.duringStop = {
            tor.duringStop = {}
            tor.coordinator.pendingTimerForTest()!!.cancel()
        }
        tor.coordinator.schedule(GRACE_MS)
        advanceTimeBy(GRACE_MS + 1)
        settle()
        assertEquals(1, tor.stops)
        assertEquals("Idle", tor.status)
        tor.assertStatusMatchesProcess()
    }

    @Test
    fun joiningRuntimeChildThatNeedsTheMutexDoesNotDeadlock() = runTest {
        val tor = FakeTor(this)
        val runtime = Job()
        tor.mutex.lock()
        CoroutineScope(coroutineContext + runtime).launch {
            CompletableDeferred<Unit>().await()
        }
        CoroutineScope(coroutineContext + runtime).launch {
            tor.mutex.withLock { tor.status = "Ready" }
        }
        tor.runtimeJob = runtime
        runCurrent()
        val shutdown = launch { tor.coordinator.shutdownLocked() }
        settle()
        assertTrue(shutdown.isCompleted)
        tor.mutex.unlock()
        assertTrue(runtime.isCompleted)
        tor.assertStatusMatchesProcess()
    }

    @Test
    fun rapidLockUnlockCyclesLeaveOneTimerTiedToTheLastLock() = runTest {
        val tor = FakeTor(this)
        repeat(5) {
            tor.coordinator.schedule(GRACE_MS)
            advanceTimeBy(GRACE_MS / 3)
            tor.unlock()
        }
        val lastLockAt = testScheduler.currentTime
        tor.coordinator.schedule(GRACE_MS)
        settle()
        assertEquals(1, tor.stops)
        assertEquals(listOf(lastLockAt + GRACE_MS), tor.stopTimes)
        assertEquals(5, tor.count("TOR_SHUTDOWN_CANCELLED"))
        assertEquals(1, tor.count("TOR_SHUTDOWN_GRACE_EXPIRED"))
        tor.assertStatusMatchesProcess()
    }

    @Test
    fun replacedTimerFromOlderGenerationDoesNotCloseTheSession() = runTest {
        val tor = FakeTor(this)
        tor.coordinator.schedule(GRACE_MS)
        val older = tor.coordinator.pendingArmedForTest()!!
        tor.coordinator.schedule(GRACE_MS * 10)
        launch { tor.mutex.withLock { tor.coordinator.fireLocked(older) } }
        runCurrent()
        assertEquals(0, tor.stops)
        tor.unlock()
        settle()
        assertEquals(0, tor.stops)
        assertTrue(tor.alive)
        tor.assertStatusMatchesProcess()
    }

    @Test
    fun oldTimerCallbackAfterUnlockAndRelockDoesNotCorruptNewState() = runTest {
        val tor = FakeTor(this)
        tor.coordinator.schedule(GRACE_MS)
        val older = tor.coordinator.pendingArmedForTest()!!
        tor.unlock()
        tor.coordinator.schedule(GRACE_MS)
        launch { tor.mutex.withLock { tor.coordinator.fireLocked(older) } }
        runCurrent()
        assertEquals(0, tor.stops)
        assertTrue(tor.alive)
        advanceTimeBy(GRACE_MS + 1)
        assertEquals(1, tor.stops)
        tor.assertStatusMatchesProcess()
    }

    @Test
    fun repeatedShutdownCancelAndRestartStayConsistent() = runTest {
        val tor = FakeTor(this)
        tor.mutex.withLock { tor.coordinator.shutdownLocked() }
        tor.mutex.withLock { tor.coordinator.shutdownLocked() }
        assertEquals(1, tor.stops)
        tor.assertStatusMatchesProcess()
        tor.coordinator.cancel()
        tor.coordinator.cancel()
        assertEquals(0, tor.count("TOR_SHUTDOWN_CANCELLED"))
        tor.unlock()
        tor.unlock()
        assertEquals(1, tor.starts)
        tor.assertStatusMatchesProcess()
        tor.coordinator.schedule(GRACE_MS)
        settle()
        assertEquals(2, tor.stops)
        tor.coordinator.cancel()
        assertEquals(0, tor.count("TOR_SHUTDOWN_CANCELLED"))
        tor.assertStatusMatchesProcess()
    }

    private fun TestScope.settle() {
        advanceTimeBy(GRACE_MS * 2)
        runCurrent()
    }

    private companion object {
        const val GRACE_MS = 300_000L
    }
}

package dev.stade.transport

import dev.stade.transport.tor.TorShutdownCoordinator
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

@OptIn(ExperimentalCoroutinesApi::class)
class TorRuntimeInvalidateTest {
    private class Runtime(private val scope: TestScope) {
        val mutex = Mutex()
        var alive = true
        var status = "Ready"
        var stops = 0
        var refuseToStop = false
        var runtimeJob: Job? = null
        val events = mutableListOf<String>()
        val coordinator = TorShutdownCoordinator(
            mutex = mutex,
            scope = scope.backgroundScope,
            stopRuntimeLocked = ::stopRuntime,
            publishStopped = {
                assertFalse(alive, "Idle published while Tor still runs")
                status = "Idle"
            },
            publishStopFailed = { status = "Failed" },
            onTransition = { name -> events += name }
        )

        private fun stopRuntime(): Job? {
            if (refuseToStop) throw IllegalStateException("Tor process did not exit")
            val job = runtimeJob
            runtimeJob = null
            if (alive) stops++
            alive = false
            job?.cancel()
            return job
        }

        fun restartLocked() {
            alive = true
            status = "Ready"
        }
    }

    private fun TestScope.settle() {
        advanceTimeBy(GRACE_MS * 2)
        runCurrent()
    }

    @Test
    fun invalidatingDuringACommittedShutdownWaitsForItAndStopsOnce() = runTest {
        val tor = Runtime(this)
        val drained = CompletableDeferred<Unit>()
        tor.runtimeJob = launch { withContext(NonCancellable) { drained.await() } }
        tor.coordinator.schedule(GRACE_MS)
        advanceTimeBy(GRACE_MS + 1)
        runCurrent()
        assertFalse(tor.alive)
        assertEquals("Ready", tor.status)
        val invalidation = launch { tor.coordinator.invalidate() }
        runCurrent()
        assertFalse(invalidation.isCompleted)
        drained.complete(Unit)
        settle()
        assertTrue(invalidation.isCompleted)
        assertEquals(1, tor.stops)
        assertEquals("Idle", tor.status)
    }

    @Test
    fun invalidateDisarmsAPendingShutdownSoItCannotStopTheRestartedRuntime() = runTest {
        val tor = Runtime(this)
        tor.coordinator.schedule(GRACE_MS)
        advanceTimeBy(GRACE_MS / 2)
        tor.coordinator.invalidate()
        assertEquals(1, tor.stops)
        tor.restartLocked()
        settle()
        assertTrue(tor.alive)
        assertEquals("Ready", tor.status)
        assertEquals(1, tor.stops)
        assertEquals(0, tor.events.count { it == "TOR_SHUTDOWN" })
    }

    @Test
    fun aStaleDeadRuntimeObservationCannotStopARuntimeRestartedMeanwhile() = runTest {
        val tor = Runtime(this)
        tor.alive = false
        tor.mutex.lock()
        val replaced = async { tor.coordinator.invalidateIfDead { tor.alive } }
        runCurrent()
        assertFalse(replaced.isCompleted)
        tor.restartLocked()
        tor.mutex.unlock()
        runCurrent()
        assertFalse(replaced.await())
        assertTrue(tor.alive)
        assertEquals("Ready", tor.status)
        assertEquals(0, tor.stops)
    }

    @Test
    fun aRuntimeThatReallyDiedIsReplacedAndAPendingShutdownIsDisarmed() = runTest {
        val tor = Runtime(this)
        tor.coordinator.schedule(GRACE_MS)
        tor.alive = false
        assertTrue(tor.coordinator.invalidateIfDead { tor.alive })
        assertEquals("Idle", tor.status)
        tor.restartLocked()
        settle()
        assertTrue(tor.alive)
        assertEquals(0, tor.events.count { it == "TOR_SHUTDOWN" })
    }

    @Test
    fun anInvalidateWhoseStopFailsPublishesFailureInsteadOfIdle() = runTest {
        val tor = Runtime(this)
        tor.refuseToStop = true
        assertFailsWith<IllegalStateException> { tor.coordinator.invalidate() }
        assertTrue(tor.alive)
        assertEquals("Failed", tor.status)
        assertTrue("TOR_SHUTDOWN_FAILED" in tor.events)
    }

    @Test
    fun repeatedInvalidateAndRestartCyclesKeepStatusMatchingTheProcess() = runTest {
        val tor = Runtime(this)
        repeat(5) {
            tor.coordinator.schedule(GRACE_MS)
            advanceTimeBy(GRACE_MS / 3)
            tor.coordinator.invalidate()
            assertFalse(tor.alive)
            assertEquals("Idle", tor.status)
            tor.restartLocked()
        }
        settle()
        assertTrue(tor.alive)
        assertEquals("Ready", tor.status)
        assertEquals(5, tor.stops)
    }

    private companion object {
        const val GRACE_MS = 300_000L
    }
}

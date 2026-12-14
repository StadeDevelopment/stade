package dev.stade.transport

import dev.stade.transport.tor.TorShutdownCoordinator
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

@OptIn(ExperimentalCoroutinesApi::class)
class TorShutdownStopFailureTest {
    private class StubbornTor(scope: CoroutineScope) {
        val mutex = Mutex()
        var alive = true
        var status = "Ready"
        var refuseToStop = true
        val events = mutableListOf<String>()
        val uncaught = mutableListOf<Throwable>()
        val coordinator = TorShutdownCoordinator(
            mutex = mutex,
            scope = CoroutineScope(scope.coroutineContext + SupervisorJob() + CoroutineExceptionHandler { _, failure -> uncaught += failure }),
            stopRuntimeLocked = ::stopRuntime,
            publishStopped = { status = "Idle" },
            publishStopFailed = { status = "Failed" },
            onTransition = { name -> events += name }
        )

        private fun stopRuntime(): Job? {
            if (refuseToStop) throw IllegalStateException("Tor process did not exit")
            alive = false
            return null
        }
    }

    private fun TestScope.stubbornTor() = StubbornTor(CoroutineScope(StandardTestDispatcher(testScheduler)))

    @Test
    fun aDelayedShutdownWhoseStopFailsNeverPublishesIdleOrEscapesAsACrash() = runTest {
        val tor = stubbornTor()
        tor.coordinator.schedule(GRACE_MS)
        advanceTimeBy(GRACE_MS + 1)
        runCurrent()
        assertTrue(tor.alive)
        assertNotEquals("Idle", tor.status)
        assertTrue(tor.uncaught.isEmpty(), "stop failure escaped the timer: ${tor.uncaught}")
        assertEquals("Failed", tor.status)
        assertTrue("TOR_SHUTDOWN_FAILED" in tor.events, "events: ${tor.events}")
        assertNull(tor.coordinator.pendingArmedForTest())
    }

    @Test
    fun aDirectShutdownWhoseStopFailsReportsTheFailureWithoutPublishingIdle() = runTest {
        val tor = stubbornTor()
        assertFailsWith<IllegalStateException> { tor.mutex.withLock { tor.coordinator.shutdownLocked() } }
        assertTrue(tor.alive)
        assertNotEquals("Idle", tor.status)
        assertTrue("TOR_SHUTDOWN_FAILED" in tor.events)
    }

    @Test
    fun aLaterShutdownAfterAStopFailureStillStopsAndPublishesIdleOnce() = runTest {
        val tor = stubbornTor()
        tor.coordinator.schedule(GRACE_MS)
        advanceTimeBy(GRACE_MS + 1)
        runCurrent()
        tor.refuseToStop = false
        tor.coordinator.schedule(GRACE_MS)
        advanceTimeBy(GRACE_MS + 1)
        runCurrent()
        assertTrue(!tor.alive)
        assertEquals("Idle", tor.status)
        assertTrue(tor.uncaught.isEmpty())
        assertEquals(1, tor.events.count { it == "TOR_SHUTDOWN_FAILED" })
    }

    private companion object {
        const val GRACE_MS = 300_000L
    }
}

package dev.stade.transport.tor

import java.util.concurrent.Executor
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class SleepAwareGraceDeadlineTest {
    private var monotonicNanos = 7_000_000_000L
    private var wallMillis = 1_800_000_000_000L
    private val clock = SleepAwareElapsedClock({ monotonicNanos }, { wallMillis })
    private val heldTimers = CoroutineScope(Job() + Executor { }.asCoroutineDispatcher())
    private var stops = 0
    private val coordinator = TorShutdownCoordinator(
        mutex = Mutex(),
        scope = heldTimers,
        stopRuntimeLocked = { stops++; null },
        publishStopped = {},
        nowMillis = clock
    )

    @AfterTest
    fun releaseTimers() = heldTimers.cancel()

    private fun awake(millis: Long) {
        monotonicNanos += millis * 1_000_000L
        wallMillis += millis
    }

    private fun asleep(millis: Long) {
        wallMillis += millis
    }

    private fun stepWallClock(millis: Long) {
        wallMillis += millis
    }

    private fun lock() = coordinator.scheduleUntil(clock() + LOCK_GRACE_MS)

    private fun unlock() = runBlocking { coordinator.onResumeLocked() }

    private fun assertRuntimeReused() {
        assertEquals(0, stops, "the warm runtime must stay inside the grace period")
        assertNull(coordinator.pendingArmedForTest())
    }

    private fun assertRuntimeStopped() {
        assertEquals(1, stops, "the warm runtime must stop once the grace period has passed")
        assertNull(coordinator.pendingArmedForTest())
    }

    @Test
    fun unlockInsideTheGraceKeepsTheRuntime() {
        lock()
        awake(120_000)
        unlock()
        assertRuntimeReused()
    }

    @Test
    fun sleepingAfter299SecondsExpiresTheGrace() {
        lock()
        awake(299_000)
        asleep(5_000)
        unlock()
        assertRuntimeStopped()
    }

    @Test
    fun unlockAfterALongSleepStopsTheRuntime() {
        lock()
        awake(3_000)
        asleep(8 * 60 * 60_000L)
        unlock()
        assertRuntimeStopped()
    }

    @Test
    fun aForwardWallClockJumpEndsTheGraceEarly() {
        lock()
        awake(10_000)
        stepWallClock(60 * 60_000L)
        unlock()
        assertRuntimeStopped()
    }

    @Test
    fun aBackwardWallClockJumpEndsTheGraceInsteadOfHidingSleep() {
        lock()
        awake(10_000)
        stepWallClock(-60 * 60_000L)
        unlock()
        assertRuntimeStopped()
    }

    @Test
    fun aBackwardCorrectionLargerThanTheSleepStillEndsTheGrace() {
        lock()
        awake(10_000)
        asleep(10 * 60_000L)
        stepWallClock(-20 * 60_000L)
        unlock()
        assertRuntimeStopped()
    }

    @Test
    fun aBackwardCorrectionSmallerThanTheSleepLeavesTheRestCounted() {
        lock()
        awake(10_000)
        asleep(20 * 60_000L)
        stepWallClock(-10 * 60_000L)
        unlock()
        assertRuntimeStopped()
    }

    @Test
    fun aForwardCorrectionDuringSleepIsCounted() {
        lock()
        awake(10_000)
        asleep(2 * 60_000L)
        stepWallClock(4 * 60_000L)
        unlock()
        assertRuntimeStopped()
    }

    @Test
    fun repeatedShortSleepsAddUpAcrossSamples() {
        lock()
        repeat(9) {
            awake(20_000)
            asleep(15_000)
            clock()
        }
        unlock()
        assertRuntimeStopped()
    }

    @Test
    fun repeatedShortSleepsBelowTheGraceKeepTheRuntime() {
        lock()
        repeat(8) {
            awake(20_000)
            asleep(15_000)
            clock()
        }
        unlock()
        assertRuntimeReused()
    }

    @Test
    fun unlockOneMillisecondBeforeTheDeadlineKeepsTheRuntime() {
        lock()
        awake(LOCK_GRACE_MS - 1)
        unlock()
        assertRuntimeReused()
    }

    @Test
    fun unlockExactlyAtTheDeadlineStopsTheRuntime() {
        lock()
        awake(LOCK_GRACE_MS)
        unlock()
        assertRuntimeStopped()
    }

    @Test
    fun anExpiredRuntimeIsNeverHandedBackLater() {
        lock()
        asleep(LOCK_GRACE_MS + 1)
        unlock()
        unlock()
        lock()
        awake(1_000)
        unlock()
        assertRuntimeStopped()
    }

    @Test
    fun ordinaryClockDriftWhileAwakeDoesNotEndTheGrace() {
        lock()
        monotonicNanos += 200_000L * 1_000_000L
        wallMillis += 200_000L - 150L
        unlock()
        assertRuntimeReused()
    }
}

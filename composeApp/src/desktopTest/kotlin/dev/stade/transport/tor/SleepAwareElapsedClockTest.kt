package dev.stade.transport.tor

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class SleepAwareElapsedClockTest {
    private var monotonicNanos = 5_000_000_000L
    private var wallMillis = 1_800_000_000_000L
    private val clock = SleepAwareElapsedClock({ monotonicNanos }, { wallMillis })

    private fun advance(monotonicMs: Long, wallMs: Long) {
        monotonicNanos += monotonicMs * 1_000_000L
        wallMillis += wallMs
    }

    @Test
    fun awakeTimeAdvancesLikeTheMonotonicClock() {
        val start = clock()
        advance(1_000, 1_000)
        assertEquals(start + 1_000, clock())
    }

    @Test
    fun systemSleepCountsTowardsTheDeadline() {
        val start = clock()
        val deadline = start + 300_000
        advance(10_000, 2 * 60 * 60_000)
        assertTrue(clock() >= deadline, "two hours of sleep must exhaust a 300 s grace")
    }

    @Test
    fun aWallClockMovedBackwardsNeverRewindsElapsedTime() {
        advance(1_000, 1_000)
        val before = clock()
        advance(2_000, -3_600_000)
        assertTrue(clock() >= before + 2_000 + LOCK_GRACE_MS, "an unverifiable interval must exhaust the grace")
    }

    @Test
    fun elapsedTimeNeverDecreases() {
        var last = clock()
        repeat(50) { step ->
            advance(step.toLong() % 7, if (step % 3 == 0) -500L else 900L)
            val now = clock()
            assertTrue(now >= last)
            last = now
        }
    }
}

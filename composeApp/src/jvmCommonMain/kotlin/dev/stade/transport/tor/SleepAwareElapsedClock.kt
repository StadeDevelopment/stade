package dev.stade.transport.tor

class SleepAwareElapsedClock(
    private val monotonicNanos: () -> Long = System::nanoTime,
    private val wallMillis: () -> Long = System::currentTimeMillis
) : () -> Long {
    private var lastMonotonic = monotonicNanos() / 1_000_000L
    private var lastWall = wallMillis()
    private var unobservedTime = 0L

    @Synchronized
    override fun invoke(): Long {
        val monotonic = monotonicNanos() / 1_000_000L
        val wall = wallMillis()
        val awake = monotonic - lastMonotonic
        val passed = wall - lastWall
        if (passed > awake) {
            unobservedTime += passed - awake
        } else if (awake - passed > rewindTolerance(awake)) {
            unobservedTime += UNVERIFIABLE_INTERVAL_MILLIS
        }
        lastMonotonic = monotonic
        lastWall = wall
        return monotonic + unobservedTime
    }

    private fun rewindTolerance(awake: Long): Long = maxOf(MIN_REWIND_TOLERANCE_MILLIS, awake / DRIFT_DIVISOR)

    companion object {
        const val UNVERIFIABLE_INTERVAL_MILLIS = 24L * 60L * 60L * 1_000L
        private const val MIN_REWIND_TOLERANCE_MILLIS = 1_000L
        private const val DRIFT_DIVISOR = 1_000L
    }
}

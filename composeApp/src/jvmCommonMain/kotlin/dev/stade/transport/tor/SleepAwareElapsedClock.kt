package dev.stade.transport.tor

class SleepAwareElapsedClock(
    private val monotonicNanos: () -> Long = System::nanoTime,
    private val wallMillis: () -> Long = System::currentTimeMillis
) : () -> Long {
    private var lastMonotonic = monotonicNanos() / 1_000_000L
    private var lastWall = wallMillis()
    private var unobservedSleep = 0L

    @Synchronized
    override fun invoke(): Long {
        val monotonic = monotonicNanos() / 1_000_000L
        val wall = wallMillis()
        val awake = monotonic - lastMonotonic
        val passed = wall - lastWall
        if (passed > awake) unobservedSleep += passed - awake
        lastMonotonic = monotonic
        lastWall = wall
        return monotonic + unobservedSleep
    }
}

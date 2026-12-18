package dev.stade.contact

import kotlin.time.TimeSource

const val RADAR_EXCHANGE_WINDOW_MS = 10L * 60 * 1000

private val radarClockOrigin = TimeSource.Monotonic.markNow()

class RadarExchangeWindow(
    private val clock: () -> Long = { radarClockOrigin.elapsedNow().inWholeMilliseconds }
) {
    private var closesAtMs: Long? = null
    private var broadcasting = true

    @Synchronized
    fun noteInviteServed() {
        if (broadcasting) closesAtMs = clock() + RADAR_EXCHANGE_WINDOW_MS
    }

    @Synchronized
    fun isOpen(): Boolean {
        val closesAt = closesAtMs ?: return false
        return broadcasting && clock() < closesAt
    }

    @Synchronized
    fun remainingMs(): Long {
        val closesAt = closesAtMs ?: return 0L
        return if (broadcasting) (closesAt - clock()).coerceAtLeast(0L) else 0L
    }

    @Synchronized
    fun broadcastingChanged(active: Boolean) {
        broadcasting = active
        if (!active) closesAtMs = null
    }

    @Synchronized
    fun close() {
        closesAtMs = null
    }
}

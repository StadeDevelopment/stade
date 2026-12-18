package dev.stade.contact

import kotlinx.datetime.Clock

const val RADAR_EXCHANGE_WINDOW_MS = 10L * 60 * 1000

class RadarExchangeWindow(
    private val clock: () -> Long = { Clock.System.now().toEpochMilliseconds() }
) {
    @Volatile private var closesAtMs = 0L

    fun noteInviteServed() {
        closesAtMs = clock() + RADAR_EXCHANGE_WINDOW_MS
    }

    fun isOpen(): Boolean = clock() < closesAtMs

    fun broadcastingChanged(active: Boolean) {
    }

    fun close() {
        closesAtMs = 0L
    }
}

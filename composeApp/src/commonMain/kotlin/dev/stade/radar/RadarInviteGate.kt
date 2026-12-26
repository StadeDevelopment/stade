package dev.stade.radar

import kotlin.time.TimeSource
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

const val RADAR_CONSENT_TIMEOUT_MS = 25_000L
const val RADAR_REFUSAL_PAUSE_MS = 15_000L

private val radarGateOrigin = TimeSource.Monotonic.markNow()

class RadarInviteGate(
    private val clock: () -> Long = { radarGateOrigin.elapsedNow().inWholeMilliseconds }
) {
    private class Waiting(val id: Long, val device: String, val since: Long, val answer: (ByteArray?) -> Unit)

    private var waiting: Waiting? = null
    private var nextId = 1L
    private var refusingUntil = Long.MIN_VALUE
    private val pendingState = MutableStateFlow<Long?>(null)

    val pending: StateFlow<Long?> = pendingState.asStateFlow()

    fun request(device: String, answer: (ByteArray?) -> Unit) {
        val now = clock()
        val accepted = synchronized(this) {
            if (waiting != null || now < refusingUntil) {
                false
            } else {
                waiting = Waiting(nextId++, device, now, answer).also { pendingState.value = it.id }
                true
            }
        }
        if (!accepted) answer(null)
    }

    fun approve(id: Long, invite: ByteArray): Boolean {
        val asked = take(id) ?: return false
        val inTime = clock() - asked.since < RADAR_CONSENT_TIMEOUT_MS
        asked.answer(if (inTime) invite else null)
        return inTime
    }

    fun refuse(id: Long) {
        val asked = take(id) ?: return
        synchronized(this) { refusingUntil = clock() + RADAR_REFUSAL_PAUSE_MS }
        asked.answer(null)
    }

    fun disconnected(device: String) {
        synchronized(this) {
            if (waiting?.device != device) return
            waiting = null
            pendingState.value = null
        }
    }

    fun close() {
        val asked = synchronized(this) { waiting?.id }?.let(::take) ?: return
        asked.answer(null)
    }

    private fun take(id: Long): Waiting? = synchronized(this) {
        waiting?.takeIf { it.id == id }?.also {
            waiting = null
            pendingState.value = null
        }
    }
}

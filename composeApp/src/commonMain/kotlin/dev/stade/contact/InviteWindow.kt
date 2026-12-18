package dev.stade.contact

import dev.stade.db.StadeDb
import kotlinx.datetime.Clock

const val INVITE_WINDOW_MS = 24L * 60 * 60 * 1000

const val STADIUM_ADMISSION_WINDOW_MS = 7L * 24 * 60 * 60 * 1000

private const val INVITE_WINDOW_KV_KEY = "invite.window.until"

private const val STADIUM_ADMISSION_KV_KEY = "stadium.admission.until"

sealed class AdmissionWindowState {
    data class Open(val closesAtMs: Long) : AdmissionWindowState()
    data object Closed : AdmissionWindowState()
    data object Unavailable : AdmissionWindowState()
}

class AdmissionWindow(
    private val db: StadeDb,
    private val key: String,
    val lengthMs: Long
) {
    fun open(nowMs: Long = Clock.System.now().toEpochMilliseconds()): Boolean = store(nowMs + lengthMs)

    fun close(): Boolean = store(0L)

    fun state(nowMs: Long = Clock.System.now().toEpochMilliseconds()): AdmissionWindowState {
        val raw = try {
            db.stadeDbQueries.getKv(key).executeAsOneOrNull()
        } catch (_: Exception) {
            return AdmissionWindowState.Unavailable
        }
        val stored = raw?.decodeToString()?.toLongOrNull() ?: return AdmissionWindowState.Closed
        if (stored <= nowMs) return AdmissionWindowState.Closed
        val latest = nowMs + lengthMs
        if (stored <= latest) return AdmissionWindowState.Open(stored)
        return if (store(latest)) AdmissionWindowState.Open(latest) else AdmissionWindowState.Unavailable
    }

    fun isOpen(nowMs: Long = Clock.System.now().toEpochMilliseconds()): Boolean =
        when (state(nowMs)) {
            is AdmissionWindowState.Open -> true
            AdmissionWindowState.Closed -> false
            AdmissionWindowState.Unavailable -> throw IllegalStateException("admission window unavailable")
        }

    private fun store(untilMs: Long): Boolean = try {
        db.stadeDbQueries.putKv(key, untilMs.toString().encodeToByteArray())
        true
    } catch (_: Exception) {
        false
    }
}

fun personalInviteWindow(db: StadeDb): AdmissionWindow =
    AdmissionWindow(db, INVITE_WINDOW_KV_KEY, INVITE_WINDOW_MS)

fun stadiumAdmissionWindow(db: StadeDb): AdmissionWindow =
    AdmissionWindow(db, STADIUM_ADMISSION_KV_KEY, STADIUM_ADMISSION_WINDOW_MS)

fun openInviteWindow(db: StadeDb, nowMs: Long = Clock.System.now().toEpochMilliseconds()): Boolean =
    personalInviteWindow(db).open(nowMs)

fun inviteWindowState(db: StadeDb, nowMs: Long = Clock.System.now().toEpochMilliseconds()): AdmissionWindowState =
    personalInviteWindow(db).state(nowMs)

fun isInviteWindowOpen(db: StadeDb, nowMs: Long = Clock.System.now().toEpochMilliseconds()): Boolean =
    inviteWindowState(db, nowMs) is AdmissionWindowState.Open

fun closeInviteWindow(db: StadeDb): Boolean = personalInviteWindow(db).close()

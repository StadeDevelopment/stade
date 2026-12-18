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

private val admissionWindowLock = Any()

class AdmissionWindow(
    private val db: StadeDb,
    private val key: String,
    val lengthMs: Long
) {
    private val openedKey = "$key.opened"

    fun open(nowMs: Long = Clock.System.now().toEpochMilliseconds()): Boolean = synchronized(admissionWindowLock) {
        store(openedKey, nowMs) && store(key, nowMs + lengthMs)
    }

    fun close(): Boolean = synchronized(admissionWindowLock) { store(key, 0L) }

    fun state(nowMs: Long = Clock.System.now().toEpochMilliseconds()): AdmissionWindowState = synchronized(admissionWindowLock) {
        val stored = try {
            read(key)
        } catch (_: Exception) {
            return AdmissionWindowState.Unavailable
        } ?: return AdmissionWindowState.Closed
        if (stored <= nowMs) {
            if (stored != 0L) store(key, 0L)
            return AdmissionWindowState.Closed
        }
        val openedAt = try {
            read(openedKey)
        } catch (_: Exception) {
            return AdmissionWindowState.Unavailable
        }
        if (openedAt != null && nowMs < openedAt) {
            store(key, 0L)
            return AdmissionWindowState.Closed
        }
        val latest = nowMs + lengthMs
        if (stored <= latest) return AdmissionWindowState.Open(stored)
        return if (store(key, latest)) AdmissionWindowState.Open(latest) else AdmissionWindowState.Unavailable
    }

    fun isOpen(nowMs: Long = Clock.System.now().toEpochMilliseconds()): Boolean =
        when (state(nowMs)) {
            is AdmissionWindowState.Open -> true
            AdmissionWindowState.Closed -> false
            AdmissionWindowState.Unavailable -> throw IllegalStateException("admission window unavailable")
        }

    private fun read(name: String): Long? =
        db.stadeDbQueries.getKv(name).executeAsOneOrNull()?.decodeToString()?.toLongOrNull()

    private fun store(name: String, value: Long): Boolean = try {
        db.stadeDbQueries.putKv(name, value.toString().encodeToByteArray())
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

package dev.stade.ui.screens

import dev.stade.contact.AdmissionWindowState
import dev.stade.ui.i18n.AppStrings

enum class InviteStatusTone { Open, Hint, Error }

data class InviteStatusLine(val text: String, val tone: InviteStatusTone)

fun radarMinutesLeft(remainingMs: Long): Int =
    ((remainingMs.coerceAtLeast(0L) + 59_999L) / 60_000L).toInt()

fun inviteStatusLines(
    strings: AppStrings,
    personal: AdmissionWindowState,
    nowMs: Long,
    radarRemainingMs: Long
): List<InviteStatusLine> {
    val radarMinutes = radarMinutesLeft(radarRemainingMs)
    val radarLine = if (radarMinutes > 0) InviteStatusLine(strings.radarAdmissionOpenFor(radarMinutes), InviteStatusTone.Open) else null
    return when (personal) {
        is AdmissionWindowState.Open -> {
            val remainingMinutes = ((personal.closesAtMs - nowMs).coerceAtLeast(0L) + 59_999L) / 60_000L
            listOfNotNull(
                InviteStatusLine(strings.inviteWindowOpenFor((remainingMinutes / 60).toInt(), (remainingMinutes % 60).toInt()), InviteStatusTone.Open),
                radarLine
            )
        }
        AdmissionWindowState.Closed ->
            if (radarMinutes > 0) listOf(InviteStatusLine(strings.inviteClosedRadarOpen(radarMinutes), InviteStatusTone.Open))
            else listOf(InviteStatusLine(strings.inviteWindowClosedHint, InviteStatusTone.Hint))
        AdmissionWindowState.Unavailable ->
            listOfNotNull(InviteStatusLine(strings.inviteWindowUnavailable, InviteStatusTone.Error), radarLine)
    }
}

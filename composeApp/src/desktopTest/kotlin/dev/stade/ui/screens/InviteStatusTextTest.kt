package dev.stade.ui.screens

import dev.stade.contact.AdmissionWindowState
import dev.stade.contact.RADAR_EXCHANGE_WINDOW_MS
import dev.stade.contact.RadarExchangeWindow
import dev.stade.ui.i18n.ArabicStrings
import dev.stade.ui.i18n.EnglishStrings
import dev.stade.ui.i18n.KoreanStrings
import dev.stade.ui.i18n.PersianStrings
import dev.stade.ui.i18n.TurkishStrings
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class InviteStatusTextTest {

    private val now = 1_000_000L
    private val personalOpen = AdmissionWindowState.Open(now + 3 * 60 * 60_000L)

    private class Clock(var now: Long = 0L)

    @Test
    fun `both closed shows only the closed invite hint`() {
        val lines = inviteStatusLines(TurkishStrings, AdmissionWindowState.Closed, now, 0L)
        assertEquals(listOf(InviteStatusLine(TurkishStrings.inviteWindowClosedHint, InviteStatusTone.Hint)), lines)
    }

    @Test
    fun `only the personal invite open shows one line`() {
        val lines = inviteStatusLines(TurkishStrings, personalOpen, now, 0L)
        assertEquals(1, lines.size)
        assertEquals(TurkishStrings.inviteWindowOpenFor(3, 0), lines.single().text)
    }

    @Test
    fun `only radar open says the personal invite is closed and radar accepts new connections`() {
        val lines = inviteStatusLines(TurkishStrings, AdmissionWindowState.Closed, now, 8 * 60_000L)
        assertEquals(
            listOf(InviteStatusLine(
                "Kişisel davetin kapalı. Radar nedeniyle yeni bağlantı kabulü 8 dakika daha açık. Bu süre içinde adresin olan herkes seni ekleyebilir.",
                InviteStatusTone.Open
            )),
            lines
        )
        assertFalse(lines.single().text.contains("BLE"))
    }

    @Test
    fun `both open show both windows`() {
        val lines = inviteStatusLines(TurkishStrings, personalOpen, now, 90_000L)
        assertEquals(
            listOf(TurkishStrings.inviteWindowOpenFor(3, 0), "Radar nedeniyle yeni bağlantı kabulü 2 dakika daha açık."),
            lines.map { it.text }
        )
    }

    @Test
    fun `unreadable invite state still reports an open radar window`() {
        val lines = inviteStatusLines(TurkishStrings, AdmissionWindowState.Unavailable, now, 5 * 60_000L)
        assertEquals(listOf(InviteStatusTone.Error, InviteStatusTone.Open), lines.map { it.tone })
        assertEquals(TurkishStrings.inviteWindowUnavailable, lines.first().text)
        assertEquals(listOf(InviteStatusTone.Error), inviteStatusLines(TurkishStrings, AdmissionWindowState.Unavailable, now, 0L).map { it.tone })
    }

    @Test
    fun `radar window counts down and disappears when it expires`() {
        val clock = Clock()
        val radar = RadarExchangeWindow { clock.now }
        radar.noteInviteServed()
        assertEquals(RADAR_EXCHANGE_WINDOW_MS, radar.remainingMs())
        assertEquals(10, radarMinutesLeft(radar.remainingMs()))
        clock.now = RADAR_EXCHANGE_WINDOW_MS - 61_000L
        assertEquals(2, radarMinutesLeft(radar.remainingMs()))
        clock.now = RADAR_EXCHANGE_WINDOW_MS
        assertEquals(0L, radar.remainingMs())
        assertFalse(radar.isOpen())
        assertEquals(TurkishStrings.inviteWindowClosedHint, inviteStatusLines(TurkishStrings, AdmissionWindowState.Closed, now, radar.remainingMs()).single().text)
    }

    @Test
    fun `switching to invisible mode closes the radar indicator`() {
        val clock = Clock()
        val radar = RadarExchangeWindow { clock.now }
        radar.noteInviteServed()
        radar.broadcastingChanged(false)
        assertEquals(0L, radar.remainingMs())
        assertFalse(radar.isOpen())
        radar.broadcastingChanged(true)
        assertEquals(0L, radar.remainingMs())
    }

    @Test
    fun `indicator follows the monotonic window across a lock and unlock`() {
        val clock = Clock()
        val radar = RadarExchangeWindow { clock.now }
        radar.noteInviteServed()
        clock.now += 4 * 60_000L
        assertTrue(radar.isOpen())
        assertEquals(6, radarMinutesLeft(radar.remainingMs()))
        assertEquals(radar.isOpen(), radar.remainingMs() > 0)
        clock.now += 7 * 60_000L
        assertEquals(radar.isOpen(), radar.remainingMs() > 0)
        assertEquals(0, radarMinutesLeft(radar.remainingMs()))
    }

    @Test
    fun `every language explains both states without empty text`() {
        for (strings in listOf(EnglishStrings, TurkishStrings, ArabicStrings, KoreanStrings, PersianStrings)) {
            val closedRadar = strings.inviteClosedRadarOpen(7)
            val radarOnly = strings.radarAdmissionOpenFor(7)
            assertTrue(closedRadar.isNotBlank() && radarOnly.isNotBlank())
            assertTrue(closedRadar.contains("7") && radarOnly.contains("7"))
            assertTrue(closedRadar != strings.inviteWindowClosedHint)
        }
    }
}

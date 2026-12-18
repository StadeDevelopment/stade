package dev.stade.contact

import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import dev.stade.db.StadeDb
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue

private const val DAY = 24L * 60 * 60 * 1000

class AdmissionWindowsTest {

    private fun withDb(body: (StadeDb, JdbcSqliteDriver) -> Unit) {
        val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY)
        try {
            StadeDb.Schema.create(driver)
            body(StadeDb(driver), driver)
        } finally {
            runCatching { driver.close() }
        }
    }

    @Test
    fun `a fresh install has both windows closed`() = withDb { db, _ ->
        assertIs<AdmissionWindowState.Closed>(personalInviteWindow(db).state(1_000L))
        assertIs<AdmissionWindowState.Closed>(stadiumAdmissionWindow(db).state(1_000L))
    }

    @Test
    fun `opening the stadium admission leaves the personal invite closed`() = withDb { db, _ ->
        assertTrue(stadiumAdmissionWindow(db).open(0L))
        assertFalse(isInviteWindowOpen(db, nowMs = 1L))
        assertTrue(stadiumAdmissionWindow(db).isOpen(1L))
    }

    @Test
    fun `opening the personal invite leaves the stadium admission closed`() = withDb { db, _ ->
        assertTrue(openInviteWindow(db, nowMs = 0L))
        assertFalse(stadiumAdmissionWindow(db).isOpen(1L))
    }

    @Test
    fun `the stadium admission lasts seven days like the v26 window`() = withDb { db, _ ->
        stadiumAdmissionWindow(db).open(0L)
        assertTrue(stadiumAdmissionWindow(db).isOpen(7 * DAY - 1))
        assertFalse(stadiumAdmissionWindow(db).isOpen(7 * DAY))
    }

    @Test
    fun `the open state reports when the window closes`() = withDb { db, _ ->
        openInviteWindow(db, nowMs = 5L)
        assertEquals(AdmissionWindowState.Open(5L + DAY), inviteWindowState(db, nowMs = 6L))
    }

    @Test
    fun `closing reports success and closes`() = withDb { db, _ ->
        openInviteWindow(db, nowMs = 0L)
        assertTrue(closeInviteWindow(db))
        assertIs<AdmissionWindowState.Closed>(inviteWindowState(db, nowMs = 1L))
    }

    @Test
    fun `storage failures are reported and never read as open`() = withDb { db, driver ->
        openInviteWindow(db, nowMs = 0L)
        driver.close()
        assertFalse(openInviteWindow(db, nowMs = 1L))
        assertFalse(closeInviteWindow(db))
        assertIs<AdmissionWindowState.Unavailable>(inviteWindowState(db, nowMs = 1L))
        assertFalse(isInviteWindowOpen(db, nowMs = 1L))
        assertTrue(runCatching { personalInviteWindow(db).isOpen(1L) }.isFailure, "the engine must see an unreadable window as unavailable")
    }

    @Test
    fun `the radar exchange opens only when an invite is served and is short lived`() {
        var now = 1_000L
        val radar = RadarExchangeWindow { now }
        assertFalse(radar.isOpen())
        radar.noteInviteServed()
        now += RADAR_EXCHANGE_WINDOW_MS - 1
        assertTrue(radar.isOpen())
        now += 1
        assertFalse(radar.isOpen())
    }

    @Test
    fun `the radar exchange does not survive a restart and can be closed`() {
        var now = 0L
        val radar = RadarExchangeWindow { now }
        radar.noteInviteServed()
        radar.close()
        assertFalse(radar.isOpen())
        radar.noteInviteServed()
        assertFalse(RadarExchangeWindow { now }.isOpen())
    }

    @Test
    fun `going invisible or leaving broadcast closes the radar exchange at once`() {
        var now = 0L
        val radar = RadarExchangeWindow { now }
        radar.noteInviteServed()
        radar.broadcastingChanged(false)
        assertFalse(radar.isOpen(), "an invisible device must stop admitting radar strangers")
        radar.broadcastingChanged(true)
        assertFalse(radar.isOpen(), "broadcasting again must not reopen admission until an invite is served")
        radar.noteInviteServed()
        assertTrue(radar.isOpen())
    }

    @Test
    fun `an invite served while not broadcasting does not open the radar exchange`() {
        var now = 0L
        val radar = RadarExchangeWindow { now }
        radar.broadcastingChanged(false)
        radar.noteInviteServed()
        assertFalse(radar.isOpen())
    }
}

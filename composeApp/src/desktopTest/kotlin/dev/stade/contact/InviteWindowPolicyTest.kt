package dev.stade.contact

import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import dev.stade.db.StadeDb
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

private const val HOUR_MS = 60L * 60 * 1000
private const val DAY_MS = 24 * HOUR_MS
private const val LEGACY_KEY = "invite.window.until"

private fun withPolicyDb(body: (StadeDb) -> Unit) {
    val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY)
    try {
        StadeDb.Schema.create(driver)
        body(StadeDb(driver))
    } finally {
        driver.close()
    }
}

private fun StadeDb.storeRawWindow(value: String) =
    stadeDbQueries.putKv(LEGACY_KEY, value.encodeToByteArray())

class InviteWindowPolicyTest {

    @Test
    fun `the personal invite window is twenty four hours`() {
        assertEquals(DAY_MS, INVITE_WINDOW_MS)
    }

    @Test
    fun `a deliberate share keeps the window open for at most a day`() = withPolicyDb { db ->
        val start = 10 * DAY_MS
        openInviteWindow(db, nowMs = start)
        assertTrue(isInviteWindowOpen(db, nowMs = start + DAY_MS - 1))
        assertFalse(isInviteWindowOpen(db, nowMs = start + DAY_MS))
    }

    @Test
    fun `a seven day window left by v26 is cut to one day`() = withPolicyDb { db ->
        val upgrade = 100 * DAY_MS
        db.storeRawWindow((upgrade + 6 * DAY_MS).toString())
        assertTrue(isInviteWindowOpen(db, nowMs = upgrade))
        assertFalse(isInviteWindowOpen(db, nowMs = upgrade + DAY_MS), "a window opened by v26 must not outlive the new limit")
    }

    @Test
    fun `reading a legacy window again does not restart the day`() = withPolicyDb { db ->
        val upgrade = 100 * DAY_MS
        db.storeRawWindow((upgrade + 6 * DAY_MS).toString())
        for (hour in 0 until 24) assertTrue(isInviteWindowOpen(db, nowMs = upgrade + hour * HOUR_MS))
        assertFalse(isInviteWindowOpen(db, nowMs = upgrade + DAY_MS))
        assertFalse(isInviteWindowOpen(db, nowMs = upgrade + DAY_MS + HOUR_MS))
    }

    @Test
    fun `an expired legacy window stays closed`() = withPolicyDb { db ->
        db.storeRawWindow((50 * DAY_MS).toString())
        assertFalse(isInviteWindowOpen(db, nowMs = 60 * DAY_MS))
        assertFalse(isInviteWindowOpen(db, nowMs = 60 * DAY_MS + 1))
    }

    @Test
    fun `turning the clock back does not stretch the window`() = withPolicyDb { db ->
        val shared = 200 * DAY_MS
        openInviteWindow(db, nowMs = shared)
        val rewound = shared - 10 * DAY_MS
        isInviteWindowOpen(db, nowMs = rewound)
        assertFalse(isInviteWindowOpen(db, nowMs = rewound + DAY_MS), "a rewound clock must not leave the window open longer than a day")
        assertFalse(isInviteWindowOpen(db, nowMs = shared + 1), "restoring the clock must not reopen a window that was cut")
    }

    @Test
    fun `turning the clock forward closes the window`() = withPolicyDb { db ->
        openInviteWindow(db, nowMs = 0L)
        assertFalse(isInviteWindowOpen(db, nowMs = 2 * DAY_MS))
    }

    @Test
    fun `a corrupt or negative record keeps the window closed`() = withPolicyDb { db ->
        for (bad in listOf("not-a-number", "", "-5", "9".repeat(40))) {
            db.storeRawWindow(bad)
            assertFalse(isInviteWindowOpen(db, nowMs = 1_000L), "record '$bad' must not open the window")
        }
    }

    @Test
    fun `an expiry once observed survives turning the clock back`() = withPolicyDb { db ->
        val start = 10 * DAY_MS
        openInviteWindow(db, nowMs = start)
        assertFalse(isInviteWindowOpen(db, nowMs = start + DAY_MS + HOUR_MS))
        assertFalse(isInviteWindowOpen(db, nowMs = start + HOUR_MS), "an observed expiry must not reopen when the clock goes back")
    }

    @Test
    fun `a clock moved forward and then corrected keeps the window closed`() = withPolicyDb { db ->
        val start = 10 * DAY_MS
        openInviteWindow(db, nowMs = start)
        assertFalse(isInviteWindowOpen(db, nowMs = start + 30 * DAY_MS))
        assertFalse(isInviteWindowOpen(db, nowMs = start + 2 * HOUR_MS))
    }

    @Test
    fun `a clock turned back before the opening closes the window`() = withPolicyDb { db ->
        val start = 10 * DAY_MS
        openInviteWindow(db, nowMs = start)
        assertFalse(isInviteWindowOpen(db, nowMs = start - 3 * DAY_MS), "a large clock rollback cannot be trusted to keep admission open")
        assertFalse(isInviteWindowOpen(db, nowMs = start + HOUR_MS))
    }

    @Test
    fun `a small clock rollback inside an open window keeps it open no longer than a day from now`() = withPolicyDb { db ->
        val start = 10 * DAY_MS
        openInviteWindow(db, nowMs = start)
        val back = start + 2 * HOUR_MS - 30 * 60 * 1000
        assertTrue(isInviteWindowOpen(db, nowMs = start + 2 * HOUR_MS))
        val state = inviteWindowState(db, nowMs = back)
        assertTrue(state is AdmissionWindowState.Open)
        assertTrue((state as AdmissionWindowState.Open).closesAtMs <= back + DAY_MS)
    }

    @Test
    fun `a window closed by the user is not reopened by a concurrent state read`() = withPolicyDb { db ->
        val window = personalInviteWindow(db)
        repeat(200) { round ->
            val start = (round + 10) * DAY_MS
            window.open(start + 3 * DAY_MS)
            val reader = Thread { repeat(50) { window.state(start) } }
            reader.start()
            window.close()
            reader.join()
            assertEquals(AdmissionWindowState.Closed, window.state(start), "round $round")
        }
    }
}

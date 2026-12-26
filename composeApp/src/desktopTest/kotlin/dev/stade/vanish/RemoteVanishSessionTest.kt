package dev.stade.vanish

import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import dev.stade.crypto.platformCrypto
import dev.stade.db.StadeDb
import dev.stade.message.MessageManager
import kotlinx.coroutines.runBlocking
import kotlinx.datetime.Clock
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class RemoteVanishSessionTest {
    private val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY).also { StadeDb.Schema.create(it) }
    private val db = StadeDb(driver)
    private val messages = MessageManager(db, platformCrypto())
    private val vanish = VanishManager(db, messages)
    private val now = Clock.System.now().toEpochMilliseconds()
    private val peer = "synthetic-peer"

    @AfterTest
    fun close() = driver.close()

    private fun adopt(startedAt: Long, durationMs: Long, id: String = "remote"): VanishSessionInfo? {
        vanish.adoptRemoteStartLocked(peer, id, startedAt, durationMs, now)
        return stored(id)
    }

    private fun stored(id: String) = db.stadeDbQueries.selectVanishSessionsForContact(peer).executeAsList()
        .firstOrNull { it.sessionId == id }
        ?.let { VanishSessionInfo(it.sessionId, it.contactId, it.startedAt, it.durationMs) }

    @Test
    fun aRegularRemoteStartIsAdoptedUnchanged() {
        val session = assertNotNull(adopt(now - 5_000, VanishDuration.ONE_HOUR))
        assertEquals(now - 5_000 + VanishDuration.ONE_HOUR, session.deadlineAtMs)
    }

    @Test
    fun durationsOutsideTheOfferedRangeAreRefused() {
        val durations = listOf(0L, -1L, -VanishDuration.ONE_HOUR, Long.MIN_VALUE, VanishDuration.ONE_DAY + 1, Long.MAX_VALUE)
        durations.forEachIndexed { index, duration ->
            assertNull(adopt(now, duration, "present-$index"), "duration $duration")
            assertNull(adopt(now + 10 * VanishDuration.ONE_DAY, duration, "future-$index"), "duration $duration")
            assertNull(adopt(Long.MAX_VALUE, duration, "overflow-$index"), "duration $duration")
        }
    }

    @Test
    fun startsThatAreOverAreRefusedWithoutOverflow() {
        assertNull(adopt(now - VanishDuration.ONE_HOUR, VanishDuration.ONE_HOUR, "ended"))
        assertNull(adopt(Long.MIN_VALUE, VanishDuration.ONE_HOUR, "oldest"))
    }

    @Test
    fun aStartInTheFutureNeverLastsLongerThanItsDuration() {
        listOf(now + 60_000, now + 400 * VanishDuration.ONE_DAY, Long.MAX_VALUE - VanishDuration.ONE_DAY, Long.MAX_VALUE)
            .forEachIndexed { index, startedAt ->
                val session = assertNotNull(adopt(startedAt, VanishDuration.ONE_HOUR, "future-$index"))
                assertEquals(now + VanishDuration.ONE_HOUR, session.deadlineAtMs)
            }
    }

    @Test
    fun aMessageFromAPeerWhoseClockRunsAheadIsKeptForAtMostOneDay() {
        val ahead = now + 60_000 + VanishDuration.ONE_DAY
        assertTrue(vanish.ensureSweepableSessionLocked(peer, "ahead", ahead, now))
        assertEquals(now + VanishDuration.ONE_DAY, stored("ahead")?.deadlineAtMs)
        assertTrue(vanish.ensureSweepableSessionLocked(peer, "ahead", ahead, now + 1_000))
        assertTrue(vanish.ensureSweepableSessionLocked(peer, "furthest", Long.MAX_VALUE, now))
        assertEquals(now + VanishDuration.ONE_DAY, stored("furthest")?.deadlineAtMs)
    }

    @Test
    fun anExpiredMessageTagIsStillRefused() {
        assertFalse(vanish.ensureSweepableSessionLocked(peer, "expired", now, now))
        assertFalse(vanish.ensureSweepableSessionLocked(peer, "oldest", Long.MIN_VALUE, now))
        assertNull(stored("expired"))
    }

    @Test
    fun aStuckSessionStoredByAnEarlierVersionIsBroughtBackIntoRange() = runBlocking {
        db.stadeDbQueries.insertVanishSession("stuck", peer, now + 400 * VanishDuration.ONE_DAY, VanishDuration.ONE_HOUR)
        db.stadeDbQueries.insertVanishSession("negative", peer, now + 400 * VanishDuration.ONE_DAY, -VanishDuration.ONE_HOUR)
        db.stadeDbQueries.insertVanishSession("healthy", peer, now, VanishDuration.ONE_DAY)
        vanish.sweepIfExpired(peer)
        val latest = Clock.System.now().toEpochMilliseconds()
        assertTrue(assertNotNull(stored("stuck")).deadlineAtMs in now..latest + VanishDuration.ONE_HOUR)
        assertNull(stored("negative"))
        assertEquals(now + VanishDuration.ONE_DAY, stored("healthy")?.deadlineAtMs)
    }
}

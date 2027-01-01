package dev.stade.message

import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import dev.stade.crypto.platformCrypto
import dev.stade.crypto.platformPq
import dev.stade.db.StadeDb
import dev.stade.group.GroupManager
import dev.stade.stadium.StadiumManager
import dev.stade.ui.components.formatChatTime
import dev.stade.ui.components.formatExactDate
import dev.stade.ui.components.formatExactTimestamp
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.datetime.Clock
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

class ReceivedTimestampTest {
    private val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY).also { StadeDb.Schema.create(it) }
    private val db = StadeDb(driver)
    private val messages = MessageManager(db, platformCrypto())
    private val groups = GroupManager(db, platformCrypto(), platformPq())
    private val stadiums = StadiumManager(db, platformCrypto())
    private val extremes = listOf(Long.MAX_VALUE, Long.MIN_VALUE, -1L, 0L, Long.MAX_VALUE - 1)

    @AfterTest
    fun close() = driver.close()

    private fun now() = Clock.System.now().toEpochMilliseconds()

    private fun assertReadable(stamps: List<Long>) {
        val latest = now()
        stamps.forEach { assertTrue(it in 0..latest + 1_000, "stored $it, now $latest") }
        assertEquals(stamps.sorted(), stamps)
    }

    @Test
    fun directMessagesKeepTheOrderOfArrival() = runBlocking {
        extremes.forEachIndexed { index, stamp ->
            assertNotNull(messages.saveIncoming("in-$index", "peer", "synthetic $index", stamp))
        }
        messages.saveOutgoing("peer", "synthetic reply", now(), id = "reply")
        val rows = messages.observeMessages("peer").first()
        assertEquals(extremes.indices.map { "in-$it" } + "reply", rows.map { it.id })
        assertEquals("reply", messages.lastMessage("peer")?.id)
        assertReadable(rows.map { it.timestamp })
    }

    @Test
    fun aChatAlreadyHoldingTheHighestTimestampStillGrowsAtTheEnd() = runBlocking {
        db.stadeDbQueries.insertMessage("old", "peer", "IN", "synthetic", Long.MAX_VALUE, 1, 0, null)
        messages.saveIncoming("next", "peer", "synthetic", 5)
        messages.saveOutgoing("peer", "synthetic", now(), id = "last")
        assertEquals(listOf("old", "next", "last"), messages.observeMessages("peer").first().map { it.id })
        assertEquals("last", messages.lastMessage("peer")?.id)
    }

    @Test
    fun aGroupMessageFromTheFutureDoesNotStayLast() = runBlocking {
        val group = groups.createGroup("owner", "owner", "synthetic")
        extremes.forEachIndexed { index, stamp ->
            assertTrue(groups.saveIncomingGroupMessage(group.id, "in-$index", "peer", "synthetic", stamp))
        }
        groups.saveOutgoing("reply", group.id, "owner", "synthetic", now() + 1)
        val rows = groups.observeMessages(group.id).first()
        assertEquals("reply", rows.last().id)
        assertReadable(rows.map { it.timestamp })
    }

    @Test
    fun aStadiumMessageFromTheFutureDoesNotStayLast() = runBlocking {
        db.stadeDbQueries.insertStadium("followed", "owner", "synthetic", "peer", 0, "token", 1, 1)
        extremes.forEachIndexed { index, stamp ->
            assertTrue(stadiums.handleIncomingBroadcast("followed", "in-$index", 1, "synthetic", stamp))
        }
        stadiums.saveOutgoing("reply", "followed", "synthetic", now() + 1)
        val rows = stadiums.observeMessages("followed").first()
        assertEquals("reply", rows.last().id)
        assertReadable(rows.map { it.timestamp })
    }

    @Test
    fun anExtremeTimeIsShownWithoutAFailure() {
        for (stamp in extremes) {
            assertNotNull(formatChatTime(stamp))
            assertNotNull(formatExactTimestamp(stamp))
            assertNotNull(formatExactDate(stamp))
        }
    }
}

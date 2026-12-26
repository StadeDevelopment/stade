package dev.stade.contact

import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import dev.stade.chat.ArchivedChats
import dev.stade.chat.ChatWallpapers
import dev.stade.chat.PinnedChats
import dev.stade.chat.PinnedMessages
import dev.stade.chat.StarScope
import dev.stade.chat.StarredMessages
import dev.stade.crypto.platformCrypto
import dev.stade.db.StadeDb
import dev.stade.message.DraftScope
import dev.stade.message.MessageManager
import dev.stade.message.ScheduledMessageManager
import dev.stade.message.loadDraft
import dev.stade.message.saveDraft
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals

class ContactTracesTest {
    private val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY).also { StadeDb.Schema.create(it) }
    private val db = StadeDb(driver)
    private val contacts = ContactManager(db, platformCrypto())
    private val messages = MessageManager(db, platformCrypto())

    @AfterTest
    fun close() = driver.close()

    private fun keys(): List<String> = db.stadeDbQueries.selectKvPrefixed("%").executeAsList().map { it.key }

    private fun conversation(id: String) {
        val key = id.encodeToByteArray()
        db.stadeDbQueries.insertContact(id, "owner", id, key, key, key, key, key, null, 1, 0, 0, 1, "", 0, null)
        val message = messages.saveOutgoing(id, "synthetic", 1_000).id
        saveDraft(db, DraftScope.DIRECT, id, "unsent words")
        PinnedChats(db).setPinned("owner", id, true)
        ArchivedChats(db).setArchived("owner", id, true)
        PinnedMessages(db).setPinned(id, message, true)
        StarredMessages(db).setStarred("owner", message, StarScope.DIRECT, id, true)
        ChatWallpapers(db).set(id, byteArrayOf(1))
        messages.upsertReaction(message, id, "+")
        db.stadeDbQueries.insertVanishSession("session-$id", id, 1, 1_000)
        ScheduledMessageManager(db, platformCrypto()).schedule(id, "later", null, 5_000, 1)
    }

    private fun assertOnlyTheOtherConversationIsLeft() {
        assertEquals(emptyList(), keys().filter { "peer" in it }, "traces of the deleted chat are left")
        assertEquals(6, keys().size)
        assertEquals("unsent words", loadDraft(db, DraftScope.DIRECT, "other"))
        assertEquals(1, StarredMessages(db).starredIds("owner").size)
        assertEquals(1, PinnedMessages(db).pinned("other").size)
        assertEquals(1L, driver.executeQuery(null, "SELECT COUNT(*) FROM MessageReaction", { cursor ->
            cursor.next()
            app.cash.sqldelight.db.QueryResult.Value(cursor.getLong(0))
        }, 0).value)
        assertEquals(listOf("other"), db.stadeDbQueries.selectAllActiveVanishSessions().executeAsList().map { it.contactId })
    }

    @Test
    fun purgingAContactLeavesNoTraceOfTheChat() {
        conversation("peer")
        conversation("other")
        contacts.purge("peer")
        assertOnlyTheOtherConversationIsLeft()
    }

    @Test
    fun hidingAContactLeavesNoTraceOfTheChat() {
        conversation("peer")
        conversation("other")
        contacts.removeFromView("peer")
        assertOnlyTheOtherConversationIsLeft()
    }

    @Test
    fun aClosingChatDoesNotBringTheDraftBack() {
        conversation("peer")
        conversation("other")
        contacts.purge("other")
        saveDraft(db, DraftScope.DIRECT, "other", "unsent words")
        contacts.removeFromView("peer")
        saveDraft(db, DraftScope.DIRECT, "peer", "unsent words")
        assertEquals(emptyList(), keys())
    }
}

package dev.stade.message

import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import dev.stade.crypto.platformCrypto
import dev.stade.crypto.platformPq
import dev.stade.db.StadeDb
import dev.stade.group.GroupManager
import dev.stade.stadium.StadiumManager
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals

class TextSearchTest {
    private val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY).also { StadeDb.Schema.create(it) }
    private val db = StadeDb(driver)
    private val messages = MessageManager(db, platformCrypto())
    private val groups = GroupManager(db, platformCrypto(), platformPq())
    private val stadiums = StadiumManager(db, platformCrypto())
    private val parent = "0123456789abcdef0123456789abcdef"

    init {
        val key = byteArrayOf(1)
        db.stadeDbQueries.insertContact("chat", "owner", "name", key, key, key, key, key, null, 1, 0, 0, 1, "", 0, null)
        db.stadeDbQueries.insertGroup("chat", "owner", "group", "token", 1, "owner")
        db.stadeDbQueries.insertStadium("chat", "owner", "stadium", "owner", 1, "token", 0, 1)
    }

    @AfterTest
    fun close() = driver.close()

    private fun store(vararg bodies: String) = bodies.forEachIndexed { index, body ->
        db.stadeDbQueries.insertMessage("$index", "chat", "OUT", body, index.toLong(), 0, 1, null)
        groups.saveOutgoing("$index", "chat", "owner", body, index.toLong())
        stadiums.saveOutgoing("$index", "chat", body, index.toLong())
    }

    private fun assertFound(query: String, vararg expected: Int) {
        val ids = expected.map { "$it" }.sorted()
        assertEquals(ids, messages.searchInChat("chat", query).sorted(), "chat: $query")
        assertEquals(ids, groups.searchInChat("chat", query).sorted(), "group: $query")
        assertEquals(ids, stadiums.searchInChat("chat", query).sorted(), "stadium: $query")
        assertEquals(ids, messages.searchMessages("owner", query).map { it.messageId }.sorted(), "all chats: $query")
        assertEquals(ids, groups.searchMessages("owner", query).map { it.messageId }.sorted(), "all groups: $query")
        assertEquals(ids, stadiums.searchMessages("owner", query).map { it.messageId }.sorted(), "all stadiums: $query")
    }

    private fun assertFiltered(filter: SearchFilter, vararg expected: Int) {
        val ids = expected.map { "$it" }.sorted()
        assertEquals(ids, messages.filterInChat("chat", filter).sorted(), "chat: $filter")
        assertEquals(ids, groups.filterInChat("chat", filter).sorted(), "group: $filter")
        assertEquals(ids, stadiums.filterInChat("chat", filter).sorted(), "stadium: $filter")
    }

    @Test
    fun wildcardsAreSearchedAsWritten() {
        store("100% sure", "1000 sure", "file_name", "file-name", "back\\slash", "plain")
        assertFound("100%", 0)
        assertFound("%", 0)
        assertFound("e_n", 2)
        assertFound("_", 2)
        assertFound("\\", 4)
        assertFound("SURE", 0, 1)
    }

    @Test
    fun mediaSentAsAReplyIsNotATextResult() {
        val media = listOf(IMAGE_BODY_PREFIX, VIDEO_BODY_PREFIX, VOICE_BODY_PREFIX, STICKER_BODY_PREFIX)
        store(
            *media.map { it + "QUJDRA" }.toTypedArray(),
            *media.map { encodeReplyBody(parent, it + "QUJDRA") }.toTypedArray(),
            "QUJDRA in text", encodeReplyBody(parent, "QUJDRA in a reply")
        )
        assertFound("QUJDRA", 8, 9)
        assertFiltered(SearchFilter.Media, 0, 1, 4, 5)
        assertFiltered(SearchFilter.Voice, 2, 6)
        assertFiltered(SearchFilter.Stickers, 3, 7)
    }

    @Test
    fun theReplyHeaderIsNotSearched() {
        store(encodeReplyBody(parent, "an answer"), encodeReplyBody("short", "other"), REPLY_BODY_PREFIX + "broken")
        assertFound("abcdef")
        assertFound("RPL", 2)
        assertFound("short")
        assertFound("answer", 0)
        assertFound("other", 1)
        assertFound("broken", 2)
    }

    @Test
    fun textThatMentionsAMediaPrefixIsNotMedia() {
        store(encodeReplyBody(parent, "see $IMAGE_BODY_PREFIX in the notes"), "about $VOICE_BODY_PREFIX too")
        assertFiltered(SearchFilter.Media)
        assertFiltered(SearchFilter.Voice)
        assertFound("notes", 0)
    }
}

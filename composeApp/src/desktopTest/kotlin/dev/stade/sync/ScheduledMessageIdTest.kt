package dev.stade.sync

import dev.stade.contact.Contact
import dev.stade.message.ChatService
import dev.stade.message.ScheduledMessageManager
import dev.stade.message.ScheduledMessageService
import dev.stade.message.encodeReplyBody
import dev.stade.vanish.VanishManager
import kotlinx.coroutines.runBlocking
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

class ScheduledMessageIdTest {
    private val node = HelloNode("sender")
    private val queries = node.db.stadeDbQueries
    private val scheduled = ScheduledMessageManager(node.db, helloCrypto)
    private val service = ScheduledMessageService(
        scheduled, ChatService(node.messages, node.engine, VanishManager(node.db, node.messages)), node.contacts
    )
    private val contact: Contact = runBlocking {
        val peer = syntheticIdentity("peer")
        node.contacts.addFromHandshake(
            node.identity, "peer", peer.publicSigningKey, peer.publicHandshakeKey, peer.publicMlKemKey,
            peer.publicMlDsaKey, helloCrypto.randomBytes(32), true
        )
    }

    @AfterTest
    fun close() = node.driver.close()

    private fun dispatch() = runBlocking { service.dispatchDue(node.identity) }

    private fun queued(): List<String> =
        queries.selectOutboxIds(contact.id).executeAsList().map { queries.selectOutboxItem(it).executeAsOne().messageId }

    private fun waiting(): Long = scheduled.countForContact(contact.id)

    @Test
    fun aScheduledMessageKeepsItsIdAfterARestore() {
        val item = scheduled.schedule(contact.id, "synthetic", "parent", 1_000, 1)
        dispatch()
        assertEquals(listOf(item.id), queued(), "the peer can only drop a repeat if the ID stays the same")
        assertEquals(encodeReplyBody("parent", "synthetic"), assertNotNull(queries.messageById(item.id).executeAsOneOrNull()).body)

        node.messages.deleteMessages(listOf(item.id))
        queries.insertScheduledMessage(item.id, contact.id, item.body, item.replyToId, item.scheduledAt, item.createdAt)
        dispatch()
        assertEquals(listOf(item.id), queued())
        assertEquals(0, waiting())
    }

    @Test
    fun aMessageAlreadyHandedOverIsNotSentAgain() {
        for (delivered in listOf(false, true)) {
            val item = scheduled.schedule(contact.id, "synthetic $delivered", null, 1_000, 1)
            dispatch()
            if (delivered) node.messages.markDelivered(item.id, contact.id)
            val before = queued()
            queries.insertScheduledMessage(item.id, contact.id, item.body, null, item.scheduledAt, item.createdAt)
            dispatch()
            assertEquals(before, queued())
            assertEquals(0, waiting())
            assertEquals(1, queries.selectMessages(contact.id).executeAsList().count { it.body == item.body })
        }
    }

    @Test
    fun aMessageSavedButNeverQueuedIsSentWithTheSameId() {
        val item = scheduled.schedule(contact.id, "synthetic", null, 1_000, 1)
        queries.insertMessage(item.id, contact.id, "OUT", item.body, 1_000, 0, 1, null)
        dispatch()
        assertEquals(listOf(item.id), queued())
        assertEquals(1, queries.selectMessages(contact.id).executeAsList().size)
        assertEquals(0, waiting())
    }

    @Test
    fun aFailedSendKeepsTheScheduledMessage() {
        val item = scheduled.schedule(contact.id, "x".repeat(FrameCodec.MAX_LEN), null, 1_000, 1)
        dispatch()
        assertTrue(queued().isEmpty())
        assertEquals(1, waiting())
        assertEquals(null, queries.messageById(item.id).executeAsOneOrNull())
    }

    @Test
    fun aScheduledControlLineIsStoredAsTypedAndSentAsText() {
        val item = scheduled.schedule(contact.id, "STADE_IMG_V1:x", "parent", 1_000, 1)
        assertEquals("STADE_IMG_V1:x", scheduled.due(1_000).single().body)
        dispatch()
        assertEquals(encodeReplyBody("parent", "\u200BSTADE_IMG_V1:x"), assertNotNull(queries.messageById(item.id).executeAsOneOrNull()).body)
        assertEquals(listOf(item.id), queued())
    }
}

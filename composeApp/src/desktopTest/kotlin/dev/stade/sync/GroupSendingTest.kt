package dev.stade.sync

import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.datetime.Clock
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class GroupSendingTest {
    private val lab = GroupLab()

    @AfterTest
    fun close() = lab.close()

    private fun GroupNode.times(groupId: String): Map<String, Long> =
        db.stadeDbQueries.selectGroupMessages(groupId).executeAsList().associate { it.body to it.timestamp }

    @Test
    fun `a message from the future does not stay last in the group`() = runBlocking {
        val hub = lab.node("hub")
        val people = listOf("b", "c").map(lab::node)
        people.forEach { lab.befriend(it, hub) }
        val group = lab.group(hub, *people.toTypedArray())
        assertTrue(lab.eventually { (people + hub).all { it.groups.getMembers(group.id).size == 3 } })
        val (author, listener) = people
        val id = author.messages.newId()
        val frame = author.groups.signFrame(
            author.identity, group.id, id, Long.MAX_VALUE, listOf(listener.identity.id), "from the future"
        )
        assertTrue(author.engine.queueOutgoing(author.identity, author.knows(hub), id, frame, Long.MAX_VALUE))
        assertTrue(lab.eventually { "from the future" in listener.texts(group.id) }, "the relayed frame must stay valid")
        val now = Clock.System.now().toEpochMilliseconds()
        listOf(hub, listener).forEach { assertTrue(it.times(group.id).getValue("from the future") <= now) }
        delay(5)
        assertTrue(hub.groupChat.sendMessage(hub.identity, group.id, "later"))
        assertTrue(lab.eventually { "later" in listener.texts(group.id) })
        assertEquals("later", listener.texts(group.id).last())
    }

    @Test
    fun `a send that is resumed arrives once`() = runBlocking {
        val author = lab.node("author")
        val reader = lab.node("reader")
        lab.befriend(reader, author)
        val group = lab.group(author, reader)
        assertTrue(lab.eventually { reader.groups.getMembers(group.id).size == 2 })
        val id = author.messages.newId()
        repeat(2) { assertTrue(author.groupChat.sendMessage(author.identity, group.id, "synthetic", messageId = id)) }
        assertTrue(author.groupChat.sendMessage(author.identity, group.id, "after"))
        assertTrue(lab.eventually { "after" in reader.texts(group.id) })
        listOf(author, reader).forEach { assertEquals(listOf("synthetic", "after"), it.texts(group.id)) }
    }
}

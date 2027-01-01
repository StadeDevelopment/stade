package dev.stade.sync

import dev.stade.group.GRP_ACT_KICK
import dev.stade.group.GRP_ACT_RECEIPT
import dev.stade.group.GRP_INV_PREFIX
import dev.stade.group.GRP_RXN_PREFIX
import dev.stade.message.encodeReactionBody
import dev.stade.stadium.PendingStadiumJoin
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class GroupDeliveryTest {
    private val lab = GroupLab()

    @AfterTest
    fun close() = lab.close()

    private suspend fun send(from: GroupNode, to: GroupNode, body: String, id: String = from.messages.newId(), at: Long = 1L) {
        assertTrue(from.engine.queueOutgoing(from.identity, from.knows(to), id, body, at))
        assertTrue(lab.eventually { from.outbox.pendingIds(to.identity.id).isEmpty() }, "the synthetic message must arrive")
    }

    private suspend fun frame(from: GroupNode, to: GroupNode, groupId: String, payload: String) {
        val id = from.messages.newId()
        send(from, to, from.groups.signFrame(from.identity, groupId, id, 1L, emptyList(), payload), id)
    }

    private suspend fun settled(groupId: String, vararg nodes: GroupNode) {
        val ids = nodes.map { it.identity.id }.toSet()
        nodes.forEach { node ->
            assertTrue(lab.eventually { node.groups.getMembers(groupId).toSet() == ids }, "${node.identity.nickname} must see everyone")
        }
    }

    @Test
    fun `a receipt from another group is not counted`() = runBlocking {
        val author = lab.node("author")
        val reader = lab.node("reader")
        lab.befriend(reader, author)
        val shared = lab.group(author, reader)
        settled(shared.id, author, reader)
        val private = lab.group(author)
        author.groups.saveOutgoing("private-message", private.id, author.identity.id, "synthetic", 1L)
        frame(reader, author, shared.id, GRP_ACT_RECEIPT + "private-message")
        assertTrue(author.groups.deliveryCounts(private.id).isEmpty())
        author.groups.saveOutgoing("shared-message", shared.id, author.identity.id, "synthetic", 1L)
        frame(reader, author, shared.id, GRP_ACT_RECEIPT + "shared-message")
        assertEquals(1, author.groups.deliveryCounts(shared.id)["shared-message"])
    }

    @Test
    fun `an early reaction format reaches only messages of its own group`() = runBlocking {
        val author = lab.node("author")
        val reader = lab.node("reader")
        lab.befriend(reader, author)
        val shared = lab.group(author, reader)
        settled(shared.id, author, reader)
        val private = lab.group(author)
        author.groups.saveOutgoing("private-message", private.id, author.identity.id, "synthetic", 1L)
        author.groups.saveOutgoing("shared-message", shared.id, author.identity.id, "synthetic", 1L)
        listOf("private-message", "shared-message").forEach {
            send(reader, author, "$GRP_RXN_PREFIX${shared.id}:${encodeReactionBody(it, true, "+")}")
        }
        assertEquals(0, author.db.stadeDbQueries.selectReactionsForMessage("private-message").executeAsList().size)
        assertEquals(1, author.db.stadeDbQueries.selectReactionsForMessage("shared-message").executeAsList().size)
    }

    @Test
    fun `text that looks like a control line still arrives`() = runBlocking {
        val writer = lab.node("writer")
        val reader = lab.node("reader")
        lab.befriend(writer, reader)
        val texts = listOf("GRPR:hello", "STDM: is a word", "STDX:0", "STDQ:1", "STDI:x", "CTUP:", "STADE_TYP_V1:1", "STADE_PRF_V1:x")
        texts.forEach { writer.chat.send(writer.identity, writer.knows(reader), it) }
        assertTrue(lab.eventually { writer.outbox.pendingIds(reader.identity.id).isEmpty() })
        assertEquals(texts, reader.incoming(writer).map { it.removePrefix("\u200B") })
        writer.chat.send(writer.identity, writer.knows(reader), "plain")
        assertTrue(lab.eventually { "plain" in reader.incoming(writer) })
    }

    @Test
    fun `only the creator can invite`() = runBlocking {
        val creator = lab.node("creator")
        val member = lab.node("member")
        val guest = lab.node("guest")
        lab.befriend(member, creator)
        lab.befriend(guest, member)
        val group = lab.group(creator, member)
        settled(group.id, creator, member)
        val copy = assertNotNull(member.groups.getGroup(group.id))
        val code = member.groups.generateInviteLink(copy.id, copy.name, copy.inviteToken, copy.creatorStadeId)
        member.groupChat.sendGroupInviteToContact(member.identity, guest.identity.id, code)
        assertTrue(member.outbox.pendingIds(guest.identity.id).isEmpty() && guest.groups.getPendingJoinForContact(creator.identity.id) == null)
        send(member, guest, GRP_INV_PREFIX + code)
        delay(500)
        assertNull(guest.groups.getPendingJoinForContact(creator.identity.id))
        assertFalse(member.groups.isMember(group.id, guest.identity.id))
    }

    @Test
    fun `hiding a contact keeps what the groups still owe them`() = runBlocking {
        val creator = lab.node("creator")
        val member = lab.node("member")
        lab.befriend(member, creator)
        val group = lab.group(creator, member)
        settled(group.id, creator, member)
        lab.disconnect(creator, member)
        assertTrue(creator.groupChat.sendMessage(creator.identity, group.id, "for the group"))
        creator.chat.send(creator.identity, creator.knows(member), "for the chat")
        creator.contacts.removeFromView(member.identity.id)
        lab.connect(member, creator)
        assertTrue(lab.eventually { "for the group" in member.texts(group.id) }, "a hidden contact is still a member")
        assertTrue(lab.eventually { creator.outbox.pendingIds(member.identity.id).isEmpty() })
        assertEquals(emptyList(), member.incoming(creator))
    }

    @Test
    fun `a request to be added again is shown only to the person it is for`() = runBlocking {
        val asker = lab.node("asker")
        val friend = lab.node("friend")
        lab.befriend(asker, friend)
        lab.disconnect(asker, friend)
        asker.engine.markReAdd("STADE-0000-0000-0000")
        val outgoing = lab.connect(asker, friend)
        assertFalse(assertNotNull(hello(outgoing.dialer)).reAddRequest)
        lab.disconnect(asker, friend)
        val incoming = lab.connect(friend, asker)
        assertFalse(assertNotNull(hello(incoming.listener)).reAddRequest)
    }

    @Test
    fun `the person being added again sees the request in both directions`() = runBlocking {
        val asker = lab.node("asker")
        val friend = lab.node("friend")
        lab.befriend(asker, friend)
        lab.disconnect(asker, friend)
        asker.engine.markReAdd(friend.identity.id)
        asker.contacts.setAddresses(friend.identity.id, listOf(friend.address))
        assertTrue(assertNotNull(hello(lab.connect(asker, friend).dialer)).reAddRequest)
        lab.disconnect(asker, friend)
        asker.engine.markReAdd(friend.identity.id)
        assertTrue(assertNotNull(hello(lab.connect(friend, asker).listener)).reAddRequest)
    }

    @Test
    fun `members catch up with the creator after a removal and a departure`() = runBlocking {
        val creator = lab.node("creator")
        val people = listOf("b", "c", "d").map(lab::node)
        people.forEach { lab.befriend(it, creator) }
        val group = lab.group(creator, *people.toTypedArray())
        settled(group.id, creator, *people.toTypedArray())
        suspend fun agree(vararg nodes: GroupNode) = assertTrue(
            lab.eventually { nodes.map { it.groups.getGroup(group.id)?.membershipEpoch }.toSet().size == 1 },
            "the members must hold the creator's current list"
        )
        val current = assertNotNull(creator.groups.getGroup(group.id))
        assertTrue(creator.groupChat.kickMember(creator.identity, current, people[2].identity.id))
        settled(group.id, creator, people[0], people[1])
        agree(creator, people[0], people[1])
        people[1].groupChat.leaveGroup(people[1].identity, assertNotNull(people[1].groups.getGroup(group.id)))
        settled(group.id, creator, people[0])
        agree(creator, people[0])
    }

    private fun hello(end: HelloWireEnd): HelloPayload? = end.sent.toList().firstNotNullOfOrNull { frame ->
        FrameCodec.decode(frame)?.takeIf { it.type == RecordType.HELLO }?.let {
            helloJson.decodeFromString(HelloPayload.serializer(), it.payload.decodeToString())
        }
    }

    @Test
    fun `joining a stadium keeps its creator a direct contact`() = runBlocking {
        val host = lab.node("host")
        val friend = lab.node("friend")
        lab.befriend(friend, host)
        lab.disconnect(friend, host)
        host.contacts.purge(friend.identity.id)
        val stadium = host.stadiums.createStadium(host.identity.id, host.identity.id, "room")
        friend.stadiums.storePendingJoin(host.identity.id, PendingStadiumJoin(stadium.id, stadium.name, stadium.inviteToken))
        assertEquals(0, friend.knows(host).kind)
        lab.befriend(friend, host)
        assertEquals(0, friend.knows(host).kind)
    }

    @Test
    fun `one failed write does not hold back the other members`() = runBlocking {
        val hub = lab.node("hub")
        val people = listOf("b", "c", "d").map(lab::node)
        people.forEach { lab.befriend(it, hub) }
        val group = lab.group(hub, *people.toTypedArray())
        settled(group.id, hub, *people.toTypedArray())
        assertTrue(people[0].groupChat.sendMessage(people[0].identity, group.id, "before the failure"))
        people.drop(1).forEach { person -> assertTrue(lab.eventually { "before the failure" in person.texts(group.id) }) }
        assertTrue(lab.eventually { people[0].groups.deliveryCounts(group.id).values.singleOrNull() == 3 })
        delay(500)
        hub.driver.failAt("INSERT INTO Outbox")
        assertTrue(people[0].groupChat.sendMessage(people[0].identity, group.id, "through the hub"))
        assertTrue(lab.eventually { hub.driver.injected }, "the hub must reach the failing write")
        people.drop(1).forEach { person ->
            assertTrue(lab.eventually(25_000) { "through the hub" in person.texts(group.id) }, "${person.identity.nickname} must hear it")
        }
    }

    @Test
    fun `a removal passed on twice does not undo a later invitation`() = runBlocking {
        val creator = lab.node("creator")
        val member = lab.node("member")
        val guest = lab.node("guest")
        listOf(member, guest).forEach { lab.befriend(it, creator) }
        lab.befriend(guest, member)
        val group = lab.group(creator, member, guest)
        settled(group.id, creator, member, guest)
        val id = creator.messages.newId()
        val kick = creator.groups.signFrame(
            creator.identity, group.id, id, 1L, listOf("STADE-0000-0000-0000"), GRP_ACT_KICK + guest.identity.id
        )
        send(creator, member, kick, id)
        assertTrue(lab.eventually { !member.groups.isMember(group.id, guest.identity.id) })
        creator.groups.kickMemberAsCreator(group.id, guest.identity.id)
        guest.groups.leaveGroupLocally(group.id)
        lab.invite(creator, guest, group.id)
        settled(group.id, creator, member, guest)
        send(guest, member, kick, id)
        delay(300)
        assertTrue(member.groups.isMember(group.id, guest.identity.id))
    }

    @Test
    fun `a list prepared before a join does not drop the newcomer`() = runBlocking {
        val hub = lab.node("hub")
        listOf(2, 3).forEach { occurrence ->
            val member = lab.node("member-$occurrence")
            val newcomer = lab.node("newcomer-$occurrence")
            listOf(member, newcomer).forEach { lab.befriend(it, hub) }
            val group = lab.group(hub, member)
            settled(group.id, hub, member)
            assertTrue(lab.eventually { hub.outbox.pendingIds(member.identity.id).isEmpty() })
            val pause = hub.driver.pauseAt("SELECT StadeGroup.id, StadeGroup.ownerId, StadeGroup.name", occurrence)
            val syncing = launch(Dispatchers.IO) { hub.groupChat.syncRosterWith(hub.identity, member.identity.id) }
            withContext(Dispatchers.IO) { assertTrue(pause.reached.await(10, TimeUnit.SECONDS)) }
            lab.invite(hub, newcomer, group.id)
            assertTrue(lab.eventually { member.groups.isMember(group.id, newcomer.identity.id) })
            pause.resumed.countDown()
            syncing.join()
            assertTrue(lab.eventually { hub.outbox.pendingIds(member.identity.id).isEmpty() })
            assertTrue(member.groups.isMember(group.id, newcomer.identity.id))
        }
    }

    @Test
    fun `one failed read of a message is tried again on the same connection`() = runBlocking {
        val author = lab.node("author")
        val reader = lab.node("reader")
        lab.befriend(reader, author)
        val group = lab.group(author, reader)
        settled(group.id, author, reader)
        reader.driver.failAt("INSERT INTO GroupMessage")
        assertTrue(author.groupChat.sendMessage(author.identity, group.id, "synthetic"))
        assertTrue(lab.eventually { reader.driver.injected })
        assertTrue(lab.eventually(5_000) { reader.texts(group.id) == listOf("synthetic") })
        assertTrue(lab.eventually { author.outbox.pendingIds(reader.identity.id).isEmpty() })
    }

    @Test
    fun `a new contact is saved while something else is being written`() = runBlocking {
        val hub = lab.node("hub")
        val guest = lab.node("guest")
        val writing = CountDownLatch(1)
        val writer = launch(Dispatchers.IO) {
            hub.db.transaction {
                hub.db.stadeDbQueries.putKv("synthetic", byteArrayOf(1))
                writing.countDown()
                Thread.sleep(1_500)
            }
        }
        withContext(Dispatchers.IO) { assertTrue(writing.await(10, TimeUnit.SECONDS)) }
        lab.befriend(guest, hub)
        writer.join()
        assertTrue(hub.contacts.get(guest.identity.id) != null)
        assertTrue(guest.contacts.get(hub.identity.id) != null)
        assertTrue(hub.driver.failures.isEmpty(), hub.driver.failures.toString())
    }

    @Test
    fun `one failed write while sending does not leave a member out`() = runBlocking {
        val author = lab.node("author")
        val reader = lab.node("reader")
        lab.befriend(reader, author)
        val group = lab.group(author, reader)
        settled(group.id, author, reader)
        assertTrue(lab.eventually { author.outbox.pendingIds(reader.identity.id).isEmpty() })
        author.driver.failAt("INSERT INTO Outbox")
        assertTrue(author.groupChat.sendMessage(author.identity, group.id, "synthetic"))
        assertTrue(author.driver.injected)
        assertTrue(lab.eventually { reader.texts(group.id) == listOf("synthetic") })
    }

    @Test
    fun `typed text that looks like a control line arrives in a group and changes nothing`() = runBlocking {
        val creator = lab.node("creator")
        val member = lab.node("member")
        lab.befriend(creator, member)
        val group = lab.group(creator, member)
        settled(group.id, creator, member)
        val texts = listOf("STADE_TYP_V1:1", "STADE_IMG_V1:x", "STDX:0", "GRPR:x", "\u0002K:${member.identity.id}", "\u0002L:")
        texts.forEach { assertTrue(creator.groupChat.sendMessage(creator.identity, group.id, it)) }
        assertTrue(lab.eventually { member.texts(group.id).size == texts.size })
        assertEquals(texts.map { "\u200B$it" }.toSet(), member.texts(group.id).toSet())
        assertTrue(member.groups.isMember(group.id, member.identity.id))
        assertTrue(member.groups.isMember(group.id, creator.identity.id))
    }
}

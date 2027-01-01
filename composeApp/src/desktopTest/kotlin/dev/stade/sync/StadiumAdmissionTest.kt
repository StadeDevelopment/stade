package dev.stade.sync

import dev.stade.contact.PROMOTE_TO_CONTACT_PREFIX
import dev.stade.stadium.PendingStadiumJoin
import dev.stade.stadium.STD_JOIN_PREFIX
import dev.stade.stadium.STD_LEAVE_PREFIX
import dev.stade.stadium.StadiumChatService
import dev.stade.stadium.StadiumInfo
import kotlinx.coroutines.runBlocking
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class StadiumAdmissionTest {
    private val lab = HelloLab()

    @AfterTest
    fun tearDown() = lab.close()

    private fun joining(guest: HelloNode, host: HelloNode): StadiumInfo {
        val stadium = host.stadiums.createStadium(host.identity.id, host.identity.id, "room")
        guest.stadiums.storePendingJoin(host.identity.id, PendingStadiumJoin(stadium.id, stadium.name, stadium.inviteToken))
        lab.expect(guest, host)
        return stadium
    }

    private fun send(from: HelloNode, to: HelloNode, body: String) = runBlocking {
        val peer = assertNotNull(from.contacts.findByStadeId(to.identity.id))
        assertTrue(from.engine.queueOutgoing(from.identity, peer, from.messages.newId(), body, System.currentTimeMillis()))
    }

    private fun released(host: HelloNode, contactId: String): Boolean = synchronized(host.events) {
        host.events.any { it is SyncEngine.SyncEvent.StadiumContactReleased && it.contactId == contactId }
    }

    private fun eventually(waitMs: Long, condition: () -> Boolean): Boolean {
        val deadline = System.currentTimeMillis() + waitMs
        while (System.currentTimeMillis() < deadline) {
            if (condition()) return true
            Thread.sleep(25)
        }
        return condition()
    }

    private fun subscribed(host: HelloNode, guest: HelloNode): StadiumInfo {
        val stadium = joining(guest, host)
        host.engine.invitesOpenProvider = { false }
        host.engine.stadiumAdmissionProvider = { true }
        assertTrue(lab.pair(guest, host))
        assertEquals(1, host.contacts.findByStadeId(guest.identity.id)?.kind)
        return stadium
    }

    private fun disconnectBoth(a: HelloNode, b: HelloNode) = runBlocking {
        listOfNotNull(a.contacts.findByStadeId(b.identity.id)).forEach { a.engine.disconnectContact(it.id) }
        listOfNotNull(b.contacts.findByStadeId(a.identity.id)).forEach { b.engine.disconnectContact(it.id) }
    }

    @Test
    fun `a shared stadium link admits a new subscriber while the personal invite is closed`() {
        val host = lab.node("host")
        val guest = lab.node("guest")
        joining(guest, host)
        host.engine.invitesOpenProvider = { false }
        host.engine.stadiumAdmissionProvider = { true }
        assertTrue(lab.pair(guest, host), "a public stadium link must keep working without the personal invite")
        assertEquals(1, host.contacts.findByStadeId(guest.identity.id)?.kind, "the creator must not list a subscriber as a direct contact")
        assertEquals(1, guest.contacts.findByStadeId(host.identity.id)?.kind)
    }

    @Test
    fun `a subscriber who left can join again while the host keeps running`() {
        val host = lab.node("host")
        val guest = lab.node("guest")
        for (node in listOf(host, guest)) {
            StadiumChatService(node.stadiums, node.engine, node.contacts, helloCrypto).start(node.identity, lab.scope)
        }
        val stadium = subscribed(host, guest)
        fun joined() = guest.identity.id in host.stadiums.getMemberContactIds(stadium.id)
        assertTrue(eventually(8_000) { joined() })
        send(guest, host, "$STD_LEAVE_PREFIX${stadium.id}")
        assertTrue(eventually(8_000) { host.contacts.findByStadeId(guest.identity.id) == null }, "the host must release the subscriber")
        assertFalse(joined())
        disconnectBoth(host, guest)
        runBlocking { guest.engine.forgetContact(host.identity.id) }
        guest.stadiums.leaveStadium(stadium.id)
        guest.contacts.purge(host.identity.id)
        guest.engine.markReAdd(host.identity.id)
        guest.stadiums.storePendingJoin(host.identity.id, PendingStadiumJoin(stadium.id, stadium.name, stadium.inviteToken))
        assertTrue(lab.pair(guest, host))
        assertTrue(eventually(8_000) { joined() }, "the second join must be opened with the new keys")
    }

    @Test
    fun `the join token is still checked after a stadium admission`() {
        val host = lab.node("host")
        val guest = lab.node("guest")
        val stadium = joining(guest, host)
        host.engine.stadiumAdmissionProvider = { true }
        assertTrue(lab.pair(guest, host))
        val subscriber = assertNotNull(host.contacts.findByStadeId(guest.identity.id))
        assertNull(host.stadiums.handleJoinRequest(subscriber.id, "$STD_JOIN_PREFIX${stadium.id}:${"0".repeat(32)}"))
        assertNotNull(host.stadiums.handleJoinRequest(subscriber.id, "$STD_JOIN_PREFIX${stadium.id}:${stadium.inviteToken}"))
    }

    @Test
    fun `a newcomer without a stadium claim is refused while only a stadium link is open`() {
        val host = lab.node("host")
        val stranger = lab.node("stranger")
        host.stadiums.createStadium(host.identity.id, host.identity.id, "room")
        lab.expect(stranger, host)
        host.engine.invitesOpenProvider = { false }
        host.engine.stadiumAdmissionProvider = { true }
        lab.attempt(stranger, host)
        assertNull(host.contacts.findByStadeId(stranger.identity.id), "a stadium link must not add personal contacts")
        assertFalse(host.connectedTo(stranger), "the host must not keep a session with a newcomer that made no stadium claim")
    }

    @Test
    fun `with no stadium link and no personal invite a joiner gets no HELLO`() {
        val host = lab.node("host")
        val guest = lab.node("guest")
        joining(guest, host)
        host.engine.invitesOpenProvider = { false }
        host.engine.stadiumAdmissionProvider = { false }
        val listener = lab.attempt(guest, host)
        assertNull(lab.helloSentBy(listener))
        assertNull(host.contacts.findByStadeId(guest.identity.id))
    }

    @Test
    fun `a stadium admission that cannot be read refuses the joiner`() {
        val host = lab.node("host")
        val guest = lab.node("guest")
        joining(guest, host)
        host.engine.stadiumAdmissionProvider = { throw IllegalStateException("storage") }
        val listener = lab.attempt(guest, host)
        assertNull(lab.helloSentBy(listener))
        assertNull(host.contacts.findByStadeId(guest.identity.id))
    }

    @Test
    fun `a direct contact joins a stadium with every window closed and stays a direct contact`() {
        val host = lab.node("host")
        val friend = lab.node("friend")
        lab.befriend(friend, host)
        joining(friend, host)
        host.engine.stadiumAdmissionProvider = { false }
        assertTrue(lab.pair(friend, host))
        assertEquals(0, host.contacts.findByStadeId(friend.identity.id)?.kind)
    }

    @Test
    fun `a subscriber reconnects after both windows close`() {
        val host = lab.node("host")
        val guest = lab.node("guest")
        joining(guest, host)
        host.engine.stadiumAdmissionProvider = { true }
        assertTrue(lab.pair(guest, host))
        disconnectBoth(guest, host)
        host.engine.stadiumAdmissionProvider = { false }
        host.engine.invitesOpenProvider = { false }
        assertTrue(lab.pair(guest, host), "closing invites must not cut existing subscribers")
        assertEquals(1, host.contacts.findByStadeId(guest.identity.id)?.kind)
    }

    @Test
    fun `a stadium claim under a personal invite alone does not make a subscriber`() {
        val host = lab.node("host")
        val guest = lab.node("guest")
        joining(guest, host)
        host.engine.invitesOpenProvider = { true }
        host.engine.stadiumAdmissionProvider = { false }
        assertTrue(lab.pair(guest, host))
        assertEquals(0, host.contacts.findByStadeId(guest.identity.id)?.kind)
    }

    @Test
    fun `an invalid join token releases the hidden subscriber the stadium link admitted`() {
        val host = lab.node("host")
        val guest = lab.node("guest")
        val stadium = subscribed(host, guest)
        val subscriber = assertNotNull(host.contacts.findByStadeId(guest.identity.id))
        send(guest, host, "$STD_JOIN_PREFIX${stadium.id}:${"0".repeat(32)}")
        assertTrue(eventually(15_000) { released(host, subscriber.id) }, "a joiner with a wrong token must not keep a hidden contact")
        assertTrue(host.stadiums.stadiumsForContact(subscriber.id).isEmpty())
    }

    @Test
    fun `a subscriber without stadium membership cannot promote itself to a direct contact`() {
        val host = lab.node("host")
        val guest = lab.node("guest")
        subscribed(host, guest)
        send(guest, host, PROMOTE_TO_CONTACT_PREFIX)
        assertFalse(eventually(5_000) { host.contacts.findByStadeId(guest.identity.id)?.kind == 0 }, "a token-less claim must not become a direct contact")
    }

    @Test
    fun `a member admitted with the right token can still be promoted to a direct contact`() {
        val host = lab.node("host")
        val guest = lab.node("guest")
        val stadium = subscribed(host, guest)
        val subscriber = assertNotNull(host.contacts.findByStadeId(guest.identity.id))
        send(guest, host, "$STD_JOIN_PREFIX${stadium.id}:${stadium.inviteToken}")
        assertTrue(eventually(15_000) { host.stadiums.stadiumsForContact(subscriber.id).isNotEmpty() })
        send(guest, host, PROMOTE_TO_CONTACT_PREFIX)
        assertTrue(eventually(15_000) { host.contacts.findByStadeId(guest.identity.id)?.kind == 0 })
        assertFalse(released(host, subscriber.id))
    }

    @Test
    fun `a direct contact sending a wrong join token is never released`() {
        val host = lab.node("host")
        val friend = lab.node("friend")
        lab.befriend(friend, host)
        val stadium = host.stadiums.createStadium(host.identity.id, host.identity.id, "room")
        assertTrue(lab.pair(friend, host))
        val direct = assertNotNull(host.contacts.findByStadeId(friend.identity.id))
        send(friend, host, "$STD_JOIN_PREFIX${stadium.id}:${"0".repeat(32)}")
        Thread.sleep(3_000)
        assertFalse(released(host, direct.id))
        assertEquals(0, host.contacts.findByStadeId(friend.identity.id)?.kind)
    }
}

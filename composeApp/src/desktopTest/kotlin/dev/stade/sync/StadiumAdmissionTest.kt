package dev.stade.sync

import dev.stade.stadium.PendingStadiumJoin
import dev.stade.stadium.STD_JOIN_PREFIX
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
}

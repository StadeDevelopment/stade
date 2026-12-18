package dev.stade.sync

import dev.stade.identity.LocalIdentity
import dev.stade.transport.ExpectedPeer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class HelloLab {
    val nodes = mutableListOf<HelloNode>()
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    fun close() {
        scope.cancel()
        nodes.forEach { runCatching { it.driver.close() } }
    }

    fun node(name: String) = HelloNode(name).also { created ->
        nodes += created
        scope.launch { created.engine.events.collect { created.events += it } }
    }

    fun helloFrame(identity: LocalIdentity, claimedId: String = identity.id, reAdd: Boolean = false, version: Int = 5): ByteArray {
        val draft = HelloPayload(
            protocolVersion = version,
            stadeId = claimedId,
            nickname = "probe",
            signingPublicKey = identity.publicSigningKey,
            handshakePublicKey = identity.publicHandshakeKey,
            mlkemPublicKey = identity.publicMlKemKey,
            mldsaPublicKey = identity.publicMlDsaKey,
            nonce = helloCrypto.randomBytes(32),
            transcriptCommitment = ByteArray(0),
            reAddRequest = reAdd,
            wireProtocol = WIRE_PROTOCOL_VERSION,
            ephemeralHandshakeKey = helloCrypto.generateAgreementKeyPair().publicKey,
            ephemeralMlKemKey = helloPq.generateMlKemKeyPair().publicKey
        )
        val hello = draft.copy(transcriptCommitment = helloCrypto.hash(handshakeTranscriptBody(draft)))
        return FrameCodec.encode(SyncRecord(RecordType.HELLO, helloJson.encodeToString(HelloPayload.serializer(), hello).encodeToByteArray()))
    }

    fun helloSentBy(end: HelloWireEnd): HelloPayload? = end.sent.toList().firstNotNullOfOrNull { frame ->
        FrameCodec.decode(frame)?.takeIf { it.type == RecordType.HELLO }?.let {
            helloJson.decodeFromString(HelloPayload.serializer(), it.payload.decodeToString())
        }
    }

    fun probe(responder: HelloNode, frames: List<ByteArray>, watchMs: Long = 2_000): HelloWireEnd = runBlocking {
        val wire = HelloWire("tor://prober.onion:5901", "tor://responder.onion:5901")
        val job = scope.launch { responder.engine.handleConnection(responder.identity, wire.listener) }
        frames.forEach { frame -> runCatching { wire.dialer.send(frame) } }
        withTimeoutOrNull(watchMs) { job.join() }
        job.cancel()
        wire.listener
    }

    fun pair(dialer: HelloNode, listener: HelloNode, waitMs: Long = 30_000): Boolean = runBlocking {
        val wire = HelloWire("tor://${dialer.identity.nickname}.onion:5901", "tor://${listener.identity.nickname}.onion:5901")
        scope.launch { dialer.engine.handleConnection(dialer.identity, wire.dialer, outbound = true) }
        scope.launch { listener.engine.handleConnection(listener.identity, wire.listener) }
        withTimeoutOrNull(waitMs) {
            while (!(dialer.connectedTo(listener) && listener.connectedTo(dialer))) delay(25)
            true
        } ?: false
    }

    fun attempt(dialer: HelloNode, listener: HelloNode, watchMs: Long = 8_000): HelloWireEnd = runBlocking {
        val wire = HelloWire("tor://${dialer.identity.nickname}.onion:5901", "tor://${listener.identity.nickname}.onion:5901")
        val dialing = scope.launch { dialer.engine.handleConnection(dialer.identity, wire.dialer, outbound = true) }
        val listening = scope.launch { listener.engine.handleConnection(listener.identity, wire.listener) }
        withTimeoutOrNull(watchMs) { listening.join() }
        dialing.cancel()
        listening.cancel()
        wire.listener
    }

    fun expect(dialer: HelloNode, listener: HelloNode) {
        val target = listener.identity
        dialer.engine.expectedPeerProvider = { ExpectedPeer(target.id, target.publicSigningKey, target.publicMlDsaKey) }
    }

    fun befriend(a: HelloNode, b: HelloNode) {
        expect(a, b)
        b.engine.invitesOpenProvider = { true }
        assertTrue(pair(a, b), "the synthetic invite pairing must complete")
        b.engine.invitesOpenProvider = { false }
        a.engine.expectedPeerProvider = { null }
        runBlocking {
            listOfNotNull(a.contacts.findByStadeId(b.identity.id)).forEach { a.engine.disconnectContact(it.id) }
            listOfNotNull(b.contacts.findByStadeId(a.identity.id)).forEach { b.engine.disconnectContact(it.id) }
        }
    }
}

class HandshakeAdmissionTest {
    private val lab = HelloLab()

    @AfterTest
    fun tearDown() = lab.close()

    private fun rejectionsAbout(node: HelloNode, peerId: String): Int = synchronized(node.events) {
        node.events.count { it is SyncEngine.SyncEvent.HandshakeRejected && it.peerId == peerId }
    }

    @Test
    fun `a dialer with every own window closed completes only when it carries the invite identity`() {
        val inviter = lab.node("inviter")
        val anonymousDialer = lab.node("anonymous-dialer")
        inviter.engine.invitesOpenProvider = { true }
        assertFalse(lab.pair(anonymousDialer, inviter, waitMs = 8_000), "a dial without the invite identity must not become a contact while the dialer window is closed")
        assertNull(runBlocking { anonymousDialer.contacts.findByStadeId(inviter.identity.id) })
        val invitedDialer = lab.node("invited-dialer")
        lab.expect(invitedDialer, inviter)
        assertTrue(lab.pair(invitedDialer, inviter), "a dial that carries the invite identity must complete with the dialer window closed")
        assertNotNull(runBlocking { invitedDialer.contacts.findByStadeId(inviter.identity.id) })
    }

    @Test
    fun `a stranger claiming a known contact id on another protocol version gets no HELLO`() {
        val responder = lab.node("responder")
        val friend = lab.node("friend")
        lab.befriend(friend, responder)
        val forged = lab.helloFrame(syntheticIdentity("forger"), claimedId = friend.identity.id, version = 6)
        val listener = lab.probe(responder, listOf(forged))
        assertNull(lab.helloSentBy(listener), "a bare known stade id must not unlock the responder HELLO")
    }

    @Test
    fun `a forged version mismatch for a known contact raises no update notice`() {
        val responder = lab.node("responder")
        val friend = lab.node("friend")
        lab.befriend(friend, responder)
        val before = rejectionsAbout(responder, friend.identity.id)
        val forged = lab.helloFrame(syntheticIdentity("forger"), claimedId = friend.identity.id, version = 6)
        lab.probe(responder, listOf(forged))
        assertNull(responder.engine.peerVersionMismatch.value, "a forged HELLO must not raise an update banner")
        assertEquals(before, rejectionsAbout(responder, friend.identity.id), "a forged HELLO must not post a notice in the contact's chat")
    }

    @Test
    fun `a known id with mismatching key sizes on another version raises no update notice`() {
        val responder = lab.node("responder")
        val friend = lab.node("friend")
        lab.befriend(friend, responder)
        val broken = friend.identity.copy(publicMlDsaKey = ByteArray(10))
        val listener = lab.probe(responder, listOf(lab.helloFrame(broken, claimedId = friend.identity.id, version = 4)))
        assertNull(lab.helloSentBy(listener))
        assertNull(responder.engine.peerVersionMismatch.value)
    }

    @Test
    fun `a genuine contact on another protocol version still gets the update notice and a HELLO`() {
        val responder = lab.node("responder")
        val friend = lab.node("friend")
        lab.befriend(friend, responder)
        val listener = lab.probe(responder, listOf(lab.helloFrame(friend.identity, version = 6)))
        assertNotNull(lab.helloSentBy(listener), "an older or newer contact must still learn that an update is needed")
        val notice = assertNotNull(responder.engine.peerVersionMismatch.value)
        assertEquals(friend.identity.id, notice.peerId)
    }

    @Test
    fun `a locked responder answers no version mismatch even for a genuine contact`() {
        val responder = lab.node("responder")
        val friend = lab.node("friend")
        lab.befriend(friend, responder)
        runBlocking { responder.engine.stopAccepting() }
        val listener = lab.probe(responder, listOf(lab.helloFrame(friend.identity, version = 6)))
        assertNull(lab.helloSentBy(listener))
    }

    @Test
    fun `an unauthenticated re-add claim does not unforget a forgotten contact`() {
        val responder = lab.node("responder")
        val friend = lab.node("friend")
        lab.befriend(friend, responder)
        val stored = assertNotNull(responder.contacts.findByStadeId(friend.identity.id))
        runBlocking { responder.engine.forgetContact(stored.id) }
        lab.probe(responder, listOf(lab.helloFrame(friend.identity, reAdd = true)))
        assertTrue(
            friend.identity.id in responder.contacts.forgottenIds(),
            "only an authenticated peer may lift a forget decision"
        )
    }

    @Test
    fun `an unauthenticated re-add claim during an open invite does not unforget either`() {
        val responder = lab.node("responder")
        val friend = lab.node("friend")
        lab.befriend(friend, responder)
        val stored = assertNotNull(responder.contacts.findByStadeId(friend.identity.id))
        runBlocking { responder.engine.forgetContact(stored.id) }
        responder.engine.invitesOpenProvider = { true }
        lab.probe(responder, listOf(lab.helloFrame(friend.identity, reAdd = true)), watchMs = 3_000)
        assertTrue(friend.identity.id in responder.contacts.forgottenIds())
        assertFalse(responder.connectedTo(friend))
    }
}

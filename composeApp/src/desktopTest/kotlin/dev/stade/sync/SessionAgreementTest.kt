package dev.stade.sync

import dev.stade.transport.Connection
import dev.stade.transport.LanTransport
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.delay
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class SessionAgreementTest {
    private val lab = HelloLab()

    @AfterTest
    fun tearDown() = lab.close()

    private class InterruptedSend : RuntimeException()

    private class FilteredConnection(
        private val wire: HelloWireEnd,
        private val beforeClose: suspend () -> Unit = {},
        private val afterSend: suspend (RecordType) -> Unit = {},
        private val passes: suspend (RecordType) -> Boolean = { true }
    ) : Connection by wire {
        override suspend fun send(frame: ByteArray) {
            val type = assertNotNull(FrameCodec.decode(frame)).type
            if (passes(type)) wire.send(frame)
            afterSend(type)
        }

        override suspend fun close() {
            beforeClose()
            wire.close()
        }
    }

    private fun friends(readderOffers: Boolean): Pair<HelloNode, HelloNode> {
        val one = lab.node("one")
        val two = lab.node("two")
        val (low, high) = if (one.identity.id < two.identity.id) one to two else two to one
        val (readder, keeper) = if (readderOffers) low to high else high to low
        lab.befriend(readder, keeper)
        assertTrue(lab.pair(readder, keeper))
        assertTrue(arrives(readder, keeper, "before"))
        disconnect(readder, keeper)
        return readder to keeper
    }

    private fun disconnect(one: HelloNode, two: HelloNode) = runBlocking {
        one.engine.disconnectContact(two.identity.id)
        two.engine.disconnectContact(one.identity.id)
    }

    private fun forget(readder: HelloNode, keeper: HelloNode) {
        runBlocking { readder.engine.forgetContact(keeper.identity.id) }
        readder.contacts.purge(keeper.identity.id)
        readder.engine.markReAdd(keeper.identity.id)
        lab.expect(readder, keeper)
        synchronized(readder.events) { readder.events.clear() }
    }

    private fun waitUntil(limitMs: Long = 6_000, condition: () -> Boolean): Boolean = runBlocking {
        withTimeoutOrNull(limitMs) {
            while (!condition()) delay(20)
            true
        } ?: false
    }

    private fun send(from: HelloNode, to: HelloNode, text: String) = runBlocking {
        val contact = assertNotNull(from.contacts.findByStadeId(to.identity.id))
        assertTrue(from.engine.queueOutgoing(from.identity, contact, "id-$text", text, 1_766_600_000_000))
    }

    private fun arrives(from: HelloNode, to: HelloNode, text: String): Boolean {
        send(from, to, text)
        return waitUntil { to.messages.isMessageInChatWith("id-$text", from.identity.id) }
    }

    private fun wire(readder: HelloNode, keeper: HelloNode) =
        HelloWire("tor://${readder.identity.nickname}.onion:5901", "tor://${keeper.identity.nickname}.onion:5901")

    private fun offered(end: HelloWireEnd): Boolean =
        end.sent.toList().any { FrameCodec.decode(it)?.type == RecordType.KEM_OFFER }

    private fun connect(readder: HelloNode, dialer: Connection, keeper: HelloNode, listener: Connection): Boolean = runBlocking {
        val dialing = lab.scope.launch { runCatching { readder.engine.handleConnection(readder.identity, dialer, outbound = true) } }
        val listening = lab.scope.launch { runCatching { keeper.engine.handleConnection(keeper.identity, listener) } }
        val ended = withTimeoutOrNull(20_000) { joinAll(dialing, listening) } != null
        dialing.cancel()
        listening.cancel()
        ended
    }

    private fun keys(node: HelloNode, peer: HelloNode) = assertNotNull(node.contacts.findByStadeId(peer.identity.id))

    private fun assertNothingStored(readder: HelloNode, keeper: HelloNode) {
        assertNull(readder.contacts.findByStadeId(keeper.identity.id), "an unconfirmed session must not be stored")
        assertFalse(readder.engine.isConnected(keeper.identity.id))
        assertEquals(0, readder.connectedEvents())
    }

    private fun assertAgreement(readder: HelloNode, keeper: HelloNode, label: String) {
        assertContentEquals(keys(keeper, readder).rootKey, keys(readder, keeper).rootKey)
        assertTrue(arrives(readder, keeper, "$label-forward"), "the re-added side must reach the peer")
        assertTrue(arrives(keeper, readder, "$label-back"), "the peer must reach the re-added side")
    }

    private fun assertReAddWorks(readder: HelloNode, keeper: HelloNode) {
        keeper.engine.invitesOpenProvider = { true }
        assertTrue(lab.pair(readder, keeper), "a re-add with the window open must complete")
        keeper.engine.invitesOpenProvider = { false }
        assertAgreement(readder, keeper, "first")
        disconnect(readder, keeper)
        assertTrue(lab.pair(keeper, readder), "the new session must resume with the window closed")
        assertAgreement(readder, keeper, "second")
    }

    @Test
    fun `a refused key offer never becomes a session`() {
        val (readder, keeper) = friends(readderOffers = true)
        forget(readder, keeper)
        val before = keys(keeper, readder)
        val wire = wire(readder, keeper)
        val refusing = FilteredConnection(wire.listener, beforeClose = {
            withTimeoutOrNull(10_000) { while (!offered(wire.dialer)) delay(5) }
        })
        val ended = connect(readder, wire.dialer, keeper, refusing)
        assertTrue(offered(wire.dialer), "the offer must have left before the refusal")
        assertNothingStored(readder, keeper)
        assertTrue(ended)
        assertContentEquals(before.rootKey, keys(keeper, readder).rootKey)
        assertContentEquals(before.ratchetState, keys(keeper, readder).ratchetState)
        assertReAddWorks(readder, keeper)
    }

    @Test
    fun `a refusal over real local sockets never becomes a session`() {
        val (readder, keeper) = friends(readderOffers = true)
        forget(readder, keeper)
        val server = LanTransport("keeper", tcpPort = 47_641, bindHost = "127.0.0.1", discoveryEnabled = false)
        val client = LanTransport("readder", tcpPort = 47_661, bindHost = "127.0.0.1", discoveryEnabled = false)
        runBlocking {
            try {
                server.start { keeper.engine.handleConnection(keeper.identity, it) }
                client.start { it.close() }
                val address = assertNotNull(server.selfAddresses().firstOrNull()).substringAfterLast(':')
                val connection = assertNotNull(client.connect("lan://127.0.0.1:$address"))
                val connected = withTimeoutOrNull(20_000) {
                    readder.engine.handleConnection(readder.identity, connection, outbound = true)
                }
                assertEquals(false, connected)
            } finally {
                server.stop()
                client.stop()
            }
        }
        assertNothingStored(readder, keeper)
        assertReAddWorks(readder, keeper)
    }

    @Test
    fun `an offer whose sender stops before storing never becomes a session`() {
        val (readder, keeper) = friends(readderOffers = false)
        forget(readder, keeper)
        val before = keys(keeper, readder)
        keeper.engine.invitesOpenProvider = { true }
        val wire = wire(readder, keeper)
        val interrupted = FilteredConnection(wire.listener, afterSend = {
            if (it == RecordType.KEM_OFFER) throw InterruptedSend()
        })
        val ended = connect(readder, wire.dialer, keeper, interrupted)
        assertTrue(offered(wire.listener))
        assertNothingStored(readder, keeper)
        assertTrue(ended)
        assertContentEquals(before.rootKey, keys(keeper, readder).rootKey)
        assertContentEquals(before.ratchetState, keys(keeper, readder).ratchetState)
        assertReAddWorks(readder, keeper)
    }

    private fun assertLostAnswersStoreNothing(readderOffers: Boolean) {
        val (readder, keeper) = friends(readderOffers)
        forget(readder, keeper)
        keeper.engine.invitesOpenProvider = { true }
        val wire = wire(readder, keeper)
        val muted = FilteredConnection(
            wire.listener,
            afterSend = { if (it == RecordType.ACK) wire.listener.close() },
            passes = { it != RecordType.ACK }
        )
        val ended = connect(readder, wire.dialer, keeper, muted)
        assertNothingStored(readder, keeper)
        assertTrue(ended)
        assertReAddWorks(readder, keeper)
    }

    @Test
    fun `a lost confirmation leaves the offering side without a session`() =
        assertLostAnswersStoreNothing(readderOffers = true)

    @Test
    fun `a lost confirmation leaves the accepting side without a session`() =
        assertLostAnswersStoreNothing(readderOffers = false)

    @Test
    fun `an open window completes when the re-added side offers the key`() {
        val (readder, keeper) = friends(readderOffers = true)
        forget(readder, keeper)
        assertReAddWorks(readder, keeper)
    }

    @Test
    fun `an open window completes when the peer offers the key`() {
        val (readder, keeper) = friends(readderOffers = false)
        forget(readder, keeper)
        assertReAddWorks(readder, keeper)
    }

    @Test
    fun `crossing dials during a re-add never leave different keys`() {
        for (readderOffers in listOf(true, false, true, false)) {
            val (readder, keeper) = friends(readderOffers)
            forget(readder, keeper)
            keeper.engine.invitesOpenProvider = { true }
            val first = wire(readder, keeper)
            val second = wire(keeper, readder)
            val jobs = listOf(
                lab.scope.launch { readder.engine.handleConnection(readder.identity, first.dialer, outbound = true) },
                lab.scope.launch { keeper.engine.handleConnection(keeper.identity, first.listener) },
                lab.scope.launch { keeper.engine.handleConnection(keeper.identity, second.dialer, outbound = true) },
                lab.scope.launch { readder.engine.handleConnection(readder.identity, second.listener) }
            )
            waitUntil { readder.connectedTo(keeper) && keeper.connectedTo(readder) }
            readder.contacts.findByStadeId(keeper.identity.id)?.let {
                assertContentEquals(keys(keeper, readder).rootKey, it.rootKey)
            }
            disconnect(readder, keeper)
            jobs.forEach { it.cancel() }
            runBlocking { jobs.joinAll() }
            assertReAddWorks(readder, keeper)
        }
    }

    @Test
    fun `messages sealed for the old session do not stop the new one`() {
        val (readder, keeper) = friends(readderOffers = true)
        forget(readder, keeper)
        send(keeper, readder, "sealed-for-the-old-session")
        assertReAddWorks(readder, keeper)
    }

    @Test
    fun `a message that arrives before the confirmation is kept`() {
        val (readder, keeper) = friends(readderOffers = true)
        forget(readder, keeper)
        keeper.engine.invitesOpenProvider = { true }
        val old = keys(keeper, readder).rootKey
        val wire = wire(readder, keeper)
        val messageSent = CompletableDeferred<Unit>()
        val reordered = FilteredConnection(wire.listener) { type ->
            if (type == RecordType.MESSAGE_BIN) messageSent.complete(Unit)
            type != RecordType.ACK || messageSent.isCompleted
        }
        lab.scope.launch { readder.engine.handleConnection(readder.identity, wire.dialer, outbound = true) }
        lab.scope.launch { keeper.engine.handleConnection(keeper.identity, reordered) }
        assertTrue(waitUntil { !keys(keeper, readder).rootKey.contentEquals(old) && keeper.connectedTo(readder) })
        send(keeper, readder, "early")
        assertTrue(waitUntil { readder.messages.isMessageInChatWith("id-early", keeper.identity.id) })
        assertAgreement(readder, keeper, "after")
    }

    @Test
    fun `a newly accepted peer is answered with a ping at once`() {
        val (readder, keeper) = friends(readderOffers = true)
        forget(readder, keeper)
        keeper.engine.invitesOpenProvider = { true }
        val wire = wire(readder, keeper)
        lab.scope.launch { readder.engine.handleConnection(readder.identity, wire.dialer, outbound = true) }
        lab.scope.launch { keeper.engine.handleConnection(keeper.identity, wire.listener) }
        assertTrue(waitUntil { wire.listener.sent.toList().any { FrameCodec.decode(it)?.type == RecordType.PING } })
    }

    @Test
    fun `an outdated claim of having no session leaves the newer live session alone`() {
        val (owner, keeper) = friends(readderOffers = true)
        val before = keys(keeper, owner).rootKey
        val outdated = HelloNode("outdated", owner.identity).also { lab.nodes += it }
        lab.expect(outdated, keeper)
        keeper.engine.invitesOpenProvider = { true }
        val wire = wire(outdated, keeper)
        val claimReady = CompletableDeferred<Unit>()
        val liveSession = CompletableDeferred<Unit>()
        val delayed = FilteredConnection(wire.dialer) { type ->
            if (type == RecordType.AUTH) {
                claimReady.complete(Unit)
                liveSession.await()
            }
            true
        }
        val dialing = lab.scope.launch { outdated.engine.handleConnection(outdated.identity, delayed, outbound = true) }
        val listening = lab.scope.launch { keeper.engine.handleConnection(keeper.identity, wire.listener) }
        runBlocking { withTimeoutOrNull(10_000) { claimReady.await() } }
        assertTrue(lab.pair(owner, keeper))
        liveSession.complete(Unit)
        val ended = runBlocking { withTimeoutOrNull(10_000) { joinAll(dialing, listening) } != null }
        assertContentEquals(before, keys(keeper, owner).rootKey, "a live session must keep its keys")
        assertNull(outdated.contacts.findByStadeId(keeper.identity.id))
        assertTrue(ended)
        assertAgreement(owner, keeper, "still")
    }

    @Test
    fun `contacts that already disagree recover when one deletes and re-adds with the window open`() {
        for (readderOffers in listOf(true, false)) {
            val (readder, keeper) = friends(readderOffers)
            val stored = keys(readder, keeper)
            runBlocking { readder.engine.forgetContact(keeper.identity.id) }
            readder.contacts.purge(keeper.identity.id)
            readder.engine.unforget(keeper.identity.id)
            runBlocking {
                readder.contacts.addFromHandshake(
                    readder.identity, "disagreeing", stored.publicSigningKey, stored.publicHandshakeKey,
                    stored.publicMlKemKey, stored.publicMlDsaKey, helloCrypto.randomBytes(32), stored.isAlice
                )
            }
            readder.engine.markReAdd(keeper.identity.id)
            keeper.engine.invitesOpenProvider = { true }
            assertTrue(lab.pair(readder, keeper))
            send(readder, keeper, "lost-$readderOffers")
            assertFalse(waitUntil(1_500) { keeper.messages.isMessageInChatWith("id-lost-$readderOffers", readder.identity.id) })
            disconnect(readder, keeper)
            forget(readder, keeper)
            assertReAddWorks(readder, keeper)
        }
    }
}

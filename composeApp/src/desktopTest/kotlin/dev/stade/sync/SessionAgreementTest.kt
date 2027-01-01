package dev.stade.sync

import app.cash.sqldelight.db.QueryResult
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
            passes = { it != RecordType.ACK && it != RecordType.MESSAGE && it != RecordType.MESSAGE_BIN }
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
    fun `a readable answer confirms the session when only the acknowledgement is lost`() {
        for (readderOffers in listOf(true, false)) {
            val (readder, keeper) = friends(readderOffers)
            forget(readder, keeper)
            keeper.engine.invitesOpenProvider = { true }
            val wire = wire(readder, keeper)
            val unacknowledged = FilteredConnection(wire.listener) { it != RecordType.ACK }
            lab.scope.launch { runCatching { readder.engine.handleConnection(readder.identity, wire.dialer, outbound = true) } }
            lab.scope.launch { runCatching { keeper.engine.handleConnection(keeper.identity, unacknowledged) } }
            assertTrue(waitUntil { readder.connectedTo(keeper) && keeper.connectedTo(readder) })
            assertAgreement(readder, keeper, "answered")
        }
    }

    private fun storedOrder(node: HelloNode): List<String> = node.driver.executeQuery(
        null, "SELECT id FROM Message WHERE direction = 'IN' ORDER BY rowid",
        { cursor ->
            val ids = mutableListOf<String>()
            while (cursor.next().value) ids += assertNotNull(cursor.getString(0))
            QueryResult.Value(ids.toList())
        }, 0, null
    ).value

    @Test
    fun `messages written around the confirmation arrive in the order they were written`() {
        val (readder, keeper) = friends(readderOffers = true)
        forget(readder, keeper)
        keeper.engine.invitesOpenProvider = { true }
        val wire = wire(readder, keeper)
        val transit = Gate()
        val slow = HeldReceiver(wire.listener) { if (it == RecordType.ACK || it == RecordType.PING) transit.pass() }
        val old = keys(keeper, readder).rootKey
        lab.scope.launch { runCatching { readder.engine.handleConnection(readder.identity, wire.dialer, outbound = true) } }
        lab.scope.launch { runCatching { keeper.engine.handleConnection(keeper.identity, slow) } }
        assertTrue(waitUntil { keeper.connectedTo(readder) && !keys(keeper, readder).rootKey.contentEquals(old) })
        val labels = (100 until 160).map { "ordered-$it" }
        labels.take(30).forEach { send(keeper, readder, it) }
        transit.open()
        labels.drop(30).forEach { send(keeper, readder, it) }
        val expected = labels.map { "id-$it" }
        assertTrue(waitUntil { storedOrder(readder).count { it in expected } == expected.size }, "every message must arrive")
        assertEquals(expected, storedOrder(readder).filter { it in expected })
    }

    @Test
    fun `a deleted message is not sent once the session is confirmed`() {
        val (readder, keeper) = friends(readderOffers = true)
        forget(readder, keeper)
        keeper.engine.invitesOpenProvider = { true }
        val wire = wire(readder, keeper)
        val transit = Gate()
        val slow = HeldReceiver(wire.listener) { if (it == RecordType.ACK || it == RecordType.PING) transit.pass() }
        val old = keys(keeper, readder).rootKey
        lab.scope.launch { runCatching { readder.engine.handleConnection(readder.identity, wire.dialer, outbound = true) } }
        lab.scope.launch { runCatching { keeper.engine.handleConnection(keeper.identity, slow) } }
        assertTrue(waitUntil { keeper.connectedTo(readder) && !keys(keeper, readder).rootKey.contentEquals(old) })
        send(keeper, readder, "withdrawn")
        keeper.messages.deleteMessages(listOf("id-withdrawn"))
        transit.open()
        assertAgreement(readder, keeper, "kept")
        assertFalse(readder.messages.isMessageInChatWith("id-withdrawn", keeper.identity.id))
    }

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
            assertTrue(
                waitUntil { readder.connectedTo(keeper) && keeper.connectedTo(readder) },
                "crossing dials must connect on the first attempt"
            )
            assertAgreement(readder, keeper, "crossing")
            disconnect(readder, keeper)
            jobs.forEach { it.cancel() }
            runBlocking { jobs.joinAll() }
            assertReAddWorks(readder, keeper)
        }
    }

    private class Gate {
        private val opened = CompletableDeferred<Unit>()
        fun open() = opened.complete(Unit)
        suspend fun pass() = opened.await()
    }

    private class HeldReceiver(private val wire: Connection, private val hold: suspend (RecordType) -> Unit) : Connection by wire {
        override suspend fun receive(): ByteArray? {
            val frame = wire.receive() ?: return null
            hold(assertNotNull(FrameCodec.decode(frame)).type)
            return frame
        }
    }

    private fun typesSentBy(end: HelloWireEnd) = end.sent.toList().mapNotNull { FrameCodec.decode(it)?.type }

    @Test
    fun `a follower connection does not displace the one waiting for confirmation`() {
        val (readder, keeper) = friends(readderOffers = true)
        forget(readder, keeper)
        keeper.engine.invitesOpenProvider = { true }
        val old = keys(keeper, readder).rootKey
        val follower = wire(readder, keeper)
        val leader = HelloWire("tor://keeper.onion:5901", "tor://readder.onion:5901")
        val leaderAuth = Gate()
        val followerAuth = Gate()
        val answer = Gate()
        fun authHeld(end: HelloWireEnd, gate: Gate) = HeldReceiver(end) { if (it == RecordType.AUTH) gate.pass() }
        val keeperLeader = object : Connection by authHeld(leader.dialer, leaderAuth) {
            override suspend fun send(frame: ByteArray) {
                if (FrameCodec.decode(frame)?.type == RecordType.ACK) answer.pass()
                leader.dialer.send(frame)
            }
        }
        val keeperFollower = authHeld(follower.listener, followerAuth)
        lab.scope.launch { runCatching { readder.engine.handleConnection(readder.identity, authHeld(follower.dialer, followerAuth), outbound = true) } }
        val following = lab.scope.launch { runCatching { keeper.engine.handleConnection(keeper.identity, keeperFollower) } }
        lab.scope.launch { runCatching { keeper.engine.handleConnection(keeper.identity, keeperLeader, outbound = true) } }
        lab.scope.launch { runCatching { readder.engine.handleConnection(readder.identity, authHeld(leader.listener, leaderAuth)) } }
        val ends = listOf(follower.dialer, follower.listener, leader.dialer, leader.listener)
        assertTrue(waitUntil { ends.all { RecordType.AUTH in typesSentBy(it) } })
        leaderAuth.open()
        assertTrue(waitUntil { keeper.connectedTo(readder) && !keys(keeper, readder).rootKey.contentEquals(old) })
        followerAuth.open()
        waitUntil(1_500) { following.isCompleted }
        answer.open()
        assertTrue(waitUntil { readder.connectedTo(keeper) && keeper.connectedTo(readder) }, "the waiting connection must survive")
        assertAgreement(readder, keeper, "crossing")
    }

    private fun assertOnlyOneCrossingDialChangesKeys(readderOffers: Boolean) {
        val (readder, keeper) = friends(readderOffers)
        forget(readder, keeper)
        keeper.engine.invitesOpenProvider = { true }
        val first = wire(readder, keeper)
        val second = wire(keeper, readder)
        val firstAuth = Gate()
        val secondAuth = Gate()
        val answers = Gate()
        fun held(end: HelloWireEnd, auth: Gate) = HeldReceiver(end) {
            if (it == RecordType.AUTH) auth.pass() else if (it != RecordType.HELLO) answers.pass()
        }
        lab.scope.launch { runCatching { readder.engine.handleConnection(readder.identity, held(first.dialer, firstAuth), outbound = true) } }
        lab.scope.launch { runCatching { keeper.engine.handleConnection(keeper.identity, first.listener) } }
        assertTrue(waitUntil { RecordType.AUTH in typesSentBy(first.dialer) })
        lab.scope.launch { runCatching { keeper.engine.handleConnection(keeper.identity, second.dialer, outbound = true) } }
        lab.scope.launch { runCatching { readder.engine.handleConnection(readder.identity, held(second.listener, secondAuth)) } }
        val decisive = if (readderOffers) RecordType.KEM_OFFER else RecordType.AUTH
        fun decided() = listOf(first.dialer, second.listener).count { decisive in typesSentBy(it) }
        if (readderOffers) assertTrue(waitUntil { RecordType.AUTH in typesSentBy(second.listener) })
        else assertFalse(waitUntil(700) { decided() > 1 }, "a second connection must wait while the first one is being checked")
        firstAuth.open()
        secondAuth.open()
        assertFalse(waitUntil(1_500) { decided() > 1 }, "only one connection may let the peer change its keys")
        assertEquals(1, decided())
        answers.open()
        assertTrue(waitUntil { readder.connectedTo(keeper) && keeper.connectedTo(readder) })
        assertAgreement(readder, keeper, "single")
        disconnect(readder, keeper)
    }

    @Test
    fun `only one of two crossing dials offers new keys to an older peer`() = assertOnlyOneCrossingDialChangesKeys(readderOffers = true)

    @Test
    fun `only one of two crossing dials asks an older peer for new keys`() = assertOnlyOneCrossingDialChangesKeys(readderOffers = false)

    private fun assertSilentConnectionOnlyDelays(readderOffers: Boolean) {
        val (readder, keeper) = friends(readderOffers)
        forget(readder, keeper)
        keeper.engine.invitesOpenProvider = { true }
        val silent = wire(keeper, readder)
        val real = wire(keeper, readder)
        val stall = Gate()
        val mute = FilteredConnection(silent.dialer) {
            if (it != RecordType.HELLO) stall.pass()
            true
        }
        lab.scope.launch { runCatching { keeper.engine.handleConnection(keeper.identity, mute, outbound = true) } }
        lab.scope.launch { runCatching { readder.engine.handleConnection(readder.identity, silent.listener) } }
        assertTrue(waitUntil { RecordType.AUTH in typesSentBy(silent.listener) })
        lab.scope.launch { runCatching { keeper.engine.handleConnection(keeper.identity, real.dialer, outbound = true) } }
        lab.scope.launch { runCatching { readder.engine.handleConnection(readder.identity, real.listener) } }
        assertTrue(waitUntil { readder.connectedTo(keeper) && keeper.connectedTo(readder) }, "the real connection must get through")
        assertAgreement(readder, keeper, "real")
        disconnect(readder, keeper)
    }

    @Test
    fun `a silent connection in the same name only delays the side that offers the key`() = assertSilentConnectionOnlyDelays(readderOffers = true)

    @Test
    fun `a silent connection in the same name only delays the side that accepts the key`() = assertSilentConnectionOnlyDelays(readderOffers = false)

    private fun assertUnansweredSessionKeepsItsKeys(readderOffers: Boolean) {
        val (readder, keeper) = friends(readderOffers)
        forget(readder, keeper)
        keeper.engine.invitesOpenProvider = { true }
        val old = keys(keeper, readder).rootKey
        val first = wire(readder, keeper)
        val transit = Gate()
        val slow = HeldReceiver(first.dialer) { if (it != RecordType.HELLO && it != RecordType.AUTH) transit.pass() }
        lab.scope.launch { runCatching { readder.engine.handleConnection(readder.identity, slow, outbound = true) } }
        lab.scope.launch { runCatching { keeper.engine.handleConnection(keeper.identity, first.listener) } }
        assertTrue(waitUntil { keeper.connectedTo(readder) && !keys(keeper, readder).rootKey.contentEquals(old) })
        val agreed = keys(keeper, readder).rootKey
        val unaware = HelloNode("unaware", readder.identity).also { lab.nodes += it }
        lab.expect(unaware, keeper)
        val second = wire(unaware, keeper)
        val ended = connect(unaware, second.dialer, keeper, second.listener)
        assertContentEquals(agreed, keys(keeper, readder).rootKey, "keys on their way to the peer must not be replaced")
        assertNull(unaware.contacts.findByStadeId(keeper.identity.id))
        assertTrue(ended)
        transit.open()
        assertTrue(waitUntil { readder.connectedTo(keeper) })
        assertAgreement(readder, keeper, "slow")
    }

    @Test
    fun `a second handshake keeps the keys the peer has not received yet`() = assertUnansweredSessionKeepsItsKeys(readderOffers = false)

    @Test
    fun `a second handshake keeps the keys the peer has not seen accepted yet`() = assertUnansweredSessionKeepsItsKeys(readderOffers = true)

    @Test
    fun `a re-add replaces a session whose lost connection was not noticed`() {
        for (readderOffers in listOf(true, false)) {
            val (lost, keeper) = friends(readderOffers)
            assertTrue(lab.pair(lost, keeper))
            val old = keys(keeper, lost).rootKey
            val readder = HelloNode("readder", lost.identity).also { lab.nodes += it }
            lab.expect(readder, keeper)
            keeper.engine.invitesOpenProvider = { true }
            val wire = wire(readder, keeper)
            lab.scope.launch { runCatching { readder.engine.handleConnection(readder.identity, wire.dialer, outbound = true) } }
            lab.scope.launch { runCatching { keeper.engine.handleConnection(keeper.identity, wire.listener) } }
            assertTrue(waitUntil { readder.contacts.findByStadeId(keeper.identity.id) != null }, "the first attempt must be accepted")
            assertFalse(old.contentEquals(keys(keeper, readder).rootKey))
            assertAgreement(readder, keeper, "replaced")
        }
    }

    private fun assertMessageSurvivesALostConfirmation(readderOffers: Boolean, restart: Boolean) {
        val (readder, keeper) = friends(readderOffers)
        forget(readder, keeper)
        keeper.engine.invitesOpenProvider = { true }
        val old = keys(keeper, readder).rootKey
        val wire = wire(readder, keeper)
        val unheard = FilteredConnection(wire.listener) { it == RecordType.HELLO || it == RecordType.AUTH || it == RecordType.KEM_OFFER }
        val dialing = lab.scope.launch { runCatching { readder.engine.handleConnection(readder.identity, wire.dialer, outbound = true) } }
        val listening = lab.scope.launch { runCatching { keeper.engine.handleConnection(keeper.identity, unheard) } }
        assertTrue(waitUntil { keeper.connectedTo(readder) && !keys(keeper, readder).rootKey.contentEquals(old) })
        send(keeper, readder, "written-too-early")
        runBlocking {
            wire.listener.close()
            joinAll(dialing, listening)
        }
        assertNull(readder.contacts.findByStadeId(keeper.identity.id))
        send(keeper, readder, "written-while-apart")
        val current = if (restart) HelloNode("restarted", keeper.identity, keeper.driver) else keeper
        if (restart) current.engine.invitesOpenProvider = { true }
        assertTrue(lab.pair(readder, current))
        for (id in listOf("id-written-too-early", "id-written-while-apart")) {
            assertTrue(waitUntil { readder.messages.isMessageInChatWith(id, keeper.identity.id) }, "$id must arrive")
        }
        assertAgreement(readder, current, "after")
    }

    @Test
    fun `messages written before a lost confirmation still arrive`() {
        assertMessageSurvivesALostConfirmation(readderOffers = true, restart = false)
        assertMessageSurvivesALostConfirmation(readderOffers = false, restart = false)
    }

    @Test
    fun `messages written before a lost confirmation survive a restart`() =
        assertMessageSurvivesALostConfirmation(readderOffers = true, restart = true)

    @Test
    fun `a peer whose confirmation was lost may finish after the window closed`() {
        val (readder, keeper) = friends(readderOffers = true)
        forget(readder, keeper)
        keeper.engine.invitesOpenProvider = { true }
        val wire = wire(readder, keeper)
        val muted = FilteredConnection(
            wire.listener,
            afterSend = { if (it == RecordType.ACK) wire.listener.close() },
            passes = { it == RecordType.HELLO || it == RecordType.AUTH }
        )
        connect(readder, wire.dialer, keeper, muted)
        assertNothingStored(readder, keeper)
        keeper.engine.invitesOpenProvider = { false }
        assertTrue(lab.pair(readder, keeper))
        assertAgreement(readder, keeper, "finished")
        disconnect(readder, keeper)
        val settled = keys(keeper, readder).rootKey
        forget(readder, keeper)
        val refused = wire(readder, keeper)
        assertTrue(connect(readder, refused.dialer, keeper, refused.listener))
        assertNothingStored(readder, keeper)
        assertContentEquals(settled, keys(keeper, readder).rootKey, "a proven session must need an open window again")
    }

    @Test
    fun `a contact stored again does not run on the ratchet of the deleted one`() {
        for (readderOffers in listOf(true, false)) {
            val (readder, keeper) = friends(readderOffers)
            readder.contacts.purge(keeper.identity.id)
            lab.expect(readder, keeper)
            keeper.engine.invitesOpenProvider = { true }
            assertTrue(lab.pair(readder, keeper))
            assertAgreement(readder, keeper, "stored-again")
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

package dev.stade.sync

import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import dev.stade.contact.Contact
import dev.stade.contact.ContactManager
import dev.stade.contact.HandshakeService
import dev.stade.crypto.RatchetSessions
import dev.stade.crypto.platformCrypto
import dev.stade.crypto.platformPq
import dev.stade.db.StadeDb
import dev.stade.identity.LocalIdentity
import dev.stade.identity.StadeId
import dev.stade.message.MessageManager
import dev.stade.transport.Connection
import dev.stade.vanish.VanishManager
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import java.util.Collections
import kotlin.coroutines.CoroutineContext
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

private val livenessCrypto = platformCrypto()
private val livenessPq = platformPq()

private class LivenessEnd(
    private val outbound: Channel<ByteArray>,
    private val inbound: Channel<ByteArray>,
    override val remoteAddress: String,
    private val clock: () -> Long,
    private val stampsLocalWrites: Boolean
) : Connection {
    private val gate = MutableStateFlow(false to false)
    private val closedSignal = CompletableDeferred<Unit>()
    val closed: Boolean get() = gate.value.second
    inner class Hold {
        var value: Boolean
            get() = gate.value.first
            set(hold) { gate.update { hold to it.second } }
    }
    val held = Hold()
    val received = Collections.synchronizedList(mutableListOf<ByteArray>())
    @Volatile private var anyProgressAt = clock()
    @Volatile var partialStartedAt = 0L
    @Volatile var partialProgressAt = 0L

    override val lastProgressAtMs: Long get() = anyProgressAt
    override val inboundFrameStartedAtMs: Long get() = partialStartedAt
    override val inboundFrameProgressAtMs: Long get() = partialProgressAt

    override suspend fun send(frame: ByteArray) {
        if (closed) throw IllegalStateException("closed")
        outbound.send(frame)
        if (stampsLocalWrites) anyProgressAt = clock()
    }

    private suspend fun passGate(): Boolean = !gate.first { (hold, isClosed) -> isClosed || !hold }.second

    override suspend fun receive(): ByteArray? {
        if (!passGate()) return null
        val frame = select<ByteArray?> {
            inbound.onReceiveCatching { it.getOrNull() }
            closedSignal.onAwait { null }
        } ?: return null
        if (!passGate()) return null
        anyProgressAt = clock()
        received += frame
        return frame
    }

    fun inject(frame: ByteArray) {
        inbound.trySend(frame)
    }

    override suspend fun close() {
        gate.update { it.first to true }
        closedSignal.complete(Unit)
    }
}

private class LivenessLink(
    clock: () -> Long,
    dialerName: String,
    listenerName: String,
    stampsLocalWrites: Boolean
) {
    private val toListener = Channel<ByteArray>(Channel.UNLIMITED)
    private val toDialer = Channel<ByteArray>(Channel.UNLIMITED)
    val dialerEnd = LivenessEnd(toListener, toDialer, "tor://$listenerName.onion:5901", clock, stampsLocalWrites)
    val listenerEnd = LivenessEnd(toDialer, toListener, "tor://$dialerName.onion:5901", clock, stampsLocalWrites)

    fun inject(toDialerSide: Boolean, frame: ByteArray) {
        if (toDialerSide) dialerEnd.inject(frame) else listenerEnd.inject(frame)
    }
}

private class LivenessNode(val name: String, clock: () -> Long, handshakeWork: CoroutineContext) {
    val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY)
    val db: StadeDb
    val contacts: ContactManager
    val messages: MessageManager
    val engine: SyncEngine
    val identity: LocalIdentity
    val events = Collections.synchronizedList(mutableListOf<SyncEngine.SyncEvent>())

    init {
        StadeDb.Schema.create(driver)
        db = StadeDb(driver)
        contacts = ContactManager(db, livenessCrypto, handshakeWork)
        messages = MessageManager(db, livenessCrypto)
        val vanish = VanishManager(db, messages)
        val ratchet = RatchetSessions(livenessCrypto, livenessPq, contacts)
        val outbox = Outbox(db, livenessCrypto)
        engine = SyncEngine(
            livenessCrypto, livenessPq, contacts, messages, ratchet, outbox,
            HandshakeService(livenessCrypto, livenessPq), vanish, nowMs = clock
        )
        engine.invitesOpenProvider = { true }
        val sign = livenessCrypto.generateSigningKeyPair()
        val dh = livenessCrypto.generateAgreementKeyPair()
        val kem = livenessPq.generateMlKemKeyPair()
        val dsa = livenessPq.generateMlDsaKeyPair()
        identity = LocalIdentity(
            id = StadeId.derive(sign.publicKey, dsa.publicKey, livenessCrypto::hash),
            nickname = name,
            publicSigningKey = sign.publicKey, privateSigningKey = sign.privateKey,
            publicHandshakeKey = dh.publicKey, privateHandshakeKey = dh.privateKey,
            publicMlKemKey = kem.publicKey, privateMlKemKey = kem.privateKey,
            publicMlDsaKey = dsa.publicKey, privateMlDsaKey = dsa.privateKey,
            createdAt = 0L
        )
        db.stadeDbQueries.insertIdentity(
            identity.id, identity.nickname, identity.publicSigningKey, identity.privateSigningKey,
            identity.publicHandshakeKey, identity.privateHandshakeKey,
            identity.publicMlKemKey, identity.privateMlKemKey,
            identity.publicMlDsaKey, identity.privateMlDsaKey, identity.createdAt, null
        )
    }

    fun peerContact(other: LivenessNode): Contact? = contacts.findByStadeId(other.identity.id)

    fun isConnectedTo(other: LivenessNode): Boolean {
        val contact = peerContact(other) ?: return false
        return engine.isConnected(contact.id)
    }

    fun disconnectsAfter(mark: Int): Int = synchronized(events) {
        events.drop(mark).count { it is SyncEngine.SyncEvent.ContactDisconnected }
    }

    fun connectsAfter(mark: Int): Int = synchronized(events) {
        events.drop(mark).count { it is SyncEngine.SyncEvent.ContactConnected }
    }

    fun storedMessagesFrom(other: LivenessNode): Int {
        val contact = peerContact(other) ?: return 0
        return db.stadeDbQueries.selectMessages(contact.id).executeAsList().size
    }

    fun close() = driver.close()
}

@OptIn(ExperimentalCoroutinesApi::class)
class SessionLivenessTest {

    private val nodes = mutableListOf<LivenessNode>()

    @AfterTest
    fun tearDown() {
        nodes.forEach { runCatching { it.close() } }
    }

    private fun TestScope.node(name: String): LivenessNode {
        val created = LivenessNode(name, { testScheduler.currentTime }, StandardTestDispatcher(testScheduler))
        nodes += created
        backgroundScope.launch(UnconfinedTestDispatcher(testScheduler)) {
            created.engine.events.collect { created.events += it }
        }
        return created
    }

    private fun preferredDialer(a: LivenessNode, b: LivenessNode): Pair<LivenessNode, LivenessNode> =
        if (a.identity.id < b.identity.id) a to b else b to a

    private class Attached(val link: LivenessLink, val dialerJob: Job, val listenerJob: Job)

    private fun TestScope.attach(
        dialer: LivenessNode,
        listener: LivenessNode,
        stampsLocalWrites: Boolean = false,
        scope: CoroutineScope = backgroundScope
    ): Attached {
        val link = LivenessLink({ testScheduler.currentTime }, dialer.name, listener.name, stampsLocalWrites)
        val dialerJob = scope.launch { dialer.engine.handleConnection(dialer.identity, link.dialerEnd, outbound = true) }
        val listenerJob = scope.launch { listener.engine.handleConnection(listener.identity, link.listenerEnd, outbound = false) }
        return Attached(link, dialerJob, listenerJob)
    }

    private fun TestScope.settle(ms: Long = 2_000) {
        advanceTimeBy(ms)
        runCurrent()
    }

    private fun TestScope.linked(a: LivenessNode, b: LivenessNode, stampsLocalWrites: Boolean = false): Attached {
        val (dialer, listener) = preferredDialer(a, b)
        val attached = attach(dialer, listener, stampsLocalWrites)
        var waited = 0L
        while (waited < 30_000 && !(a.isConnectedTo(b) && b.isConnectedTo(a))) {
            settle(200)
            waited += 200
        }
        assertTrue(
            a.isConnectedTo(b) && b.isConnectedTo(a),
            "the first authenticated session must come up; ${a.name} knows peer ${a.peerContact(b) != null} events ${synchronized(a.events) { a.events.toList() }}; " +
                "${b.name} knows peer ${b.peerContact(a) != null} events ${synchronized(b.events) { b.events.toList() }}; " +
                "dialer received ${attached.link.dialerEnd.received.size} closed ${attached.link.dialerEnd.closed}; " +
                "listener received ${attached.link.listenerEnd.received.size} closed ${attached.link.listenerEnd.closed}; " +
                "dialer job ${attached.dialerJob.isActive} listener job ${attached.listenerJob.isActive}"
        )
        return attached
    }

    private fun TestScope.queue(from: LivenessNode, to: LivenessNode, body: String): Boolean {
        val contact = assertNotNull(from.peerContact(to))
        var queued = false
        backgroundScope.launch {
            queued = from.engine.queueOutgoing(from.identity, contact, from.messages.newId(), body, testScheduler.currentTime)
        }
        runCurrent()
        return queued
    }

    @Test
    fun localWritesWithoutRemoteTrafficDoNotKeepADeadPeerAlive() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        val first = linked(a, b, stampsLocalWrites = true)
        val (dialer, listener) = preferredDialer(a, b)
        val mark = dialer.events.size
        first.link.dialerEnd.held.value = true
        first.listenerJob.cancel()
        settle(75_000)
        assertEquals(1, dialer.disconnectsAfter(mark), "a peer that stopped answering must be reported down within the silence limit")
        assertFalse(dialer.isConnectedTo(listener))
    }

    @Test
    fun regularAuthenticatedPingsKeepAHealthySessionUp() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        linked(a, b)
        val markA = a.events.size
        val markB = b.events.size
        settle(5 * 60_000)
        assertEquals(0, a.disconnectsAfter(markA))
        assertEquals(0, b.disconnectsAfter(markB))
        assertTrue(a.isConnectedTo(b) && b.isConnectedTo(a))
    }

    @Test
    fun aTemporaryCircuitDelayShorterThanTheSilenceLimitIsTolerated() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        val first = linked(a, b, stampsLocalWrites = true)
        val markA = a.events.size
        val markB = b.events.size
        first.link.dialerEnd.held.value = true
        first.link.listenerEnd.held.value = true
        settle(35_000)
        first.link.dialerEnd.held.value = false
        first.link.listenerEnd.held.value = false
        settle(60_000)
        assertEquals(0, a.disconnectsAfter(markA))
        assertEquals(0, b.disconnectsAfter(markB))
        assertTrue(a.isConnectedTo(b) && b.isConnectedTo(a))
    }

    @Test
    fun aDelayedButHealthySessionIsNotReplacedFromTheLosingSide() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        val first = linked(a, b)
        val (preferred, other) = preferredDialer(a, b)
        first.link.dialerEnd.held.value = true
        first.link.listenerEnd.held.value = true
        settle(30_000)
        val challenger = attach(other, preferred)
        settle()
        assertTrue(challenger.link.dialerEnd.closed || challenger.link.listenerEnd.closed, "a fresh session from the losing side must not replace one that is only 30 s quiet")
        first.link.dialerEnd.held.value = false
        first.link.listenerEnd.held.value = false
        settle()
        assertFalse(first.link.dialerEnd.closed || first.link.listenerEnd.closed)
        assertTrue(a.isConnectedTo(b) && b.isConnectedTo(a))
    }

    @Test
    fun partialFrameProgressKeepsALargeTransferAlive() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        val first = linked(a, b)
        val (dialer, _) = preferredDialer(a, b)
        val mark = dialer.events.size
        val end = first.link.dialerEnd
        end.held.value = true
        end.partialStartedAt = testScheduler.currentTime
        repeat(15) {
            settle(10_000)
            end.partialProgressAt = testScheduler.currentTime
        }
        end.partialStartedAt = 0L
        end.partialProgressAt = 0L
        end.held.value = false
        settle()
        assertEquals(0, dialer.disconnectsAfter(mark), "a 150 s transfer that keeps making inbound progress must not be cut")
        assertFalse(end.closed)
    }

    @Test
    fun partialFrameProgressCannotKeepASessionAliveForever() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        val first = linked(a, b)
        val (dialer, _) = preferredDialer(a, b)
        val mark = dialer.events.size
        val end = first.link.dialerEnd
        end.held.value = true
        end.partialStartedAt = testScheduler.currentTime
        repeat(80) {
            settle(10_000)
            end.partialProgressAt = testScheduler.currentTime
        }
        assertEquals(1, dialer.disconnectsAfter(mark), "a frame that never completes must not hold the session open without bound")
    }

    @Test
    fun aLargeMessageIsDeliveredOnceAndTheSessionSurvives() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        linked(a, b)
        val markA = a.events.size
        assertTrue(queue(a, b, "x".repeat(1_500_000)))
        settle(10_000)
        assertEquals(1, b.storedMessagesFrom(a))
        assertEquals(0, a.disconnectsAfter(markA))
        assertTrue(a.isConnectedTo(b) && b.isConnectedTo(a))
    }

    @Test
    fun aStaleSessionIsReplacedByAnAuthenticatedReconnectFromEitherSide() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        val first = linked(a, b)
        val (preferred, other) = preferredDialer(a, b)
        first.link.dialerEnd.held.value = true
        first.link.listenerEnd.held.value = true
        settle(45_000)
        val markP = preferred.events.size
        val markO = other.events.size
        val second = attach(other, preferred)
        settle()
        assertFalse(second.link.dialerEnd.closed || second.link.listenerEnd.closed, "a session silent for more than 40 s must yield to an authenticated reconnect")
        assertTrue(first.link.dialerEnd.closed && first.link.listenerEnd.closed, "the stale session must be retired")
        assertEquals(0, preferred.disconnectsAfter(markP), "retiring the stale session must not report the peer down")
        assertEquals(0, other.disconnectsAfter(markO), "retiring the stale session must not report the peer down")
        assertTrue(a.isConnectedTo(b) && b.isConnectedTo(a))
    }

    @Test
    fun rapidReconnectsLeaveExactlyOneLiveSessionAndNoLateDisconnect() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        var current = linked(a, b)
        val (preferred, other) = preferredDialer(a, b)
        val markP = preferred.events.size
        val markO = other.events.size
        val retired = mutableListOf<Attached>()
        repeat(10) {
            retired += current
            current = attach(preferred, other)
            settle(500)
        }
        settle(5_000)
        retired.forEach { assertTrue(it.link.dialerEnd.closed && it.link.listenerEnd.closed) }
        assertFalse(current.link.dialerEnd.closed || current.link.listenerEnd.closed)
        assertEquals(0, preferred.disconnectsAfter(markP), "replaced sessions must not report the peer down")
        assertEquals(0, other.disconnectsAfter(markO), "replaced sessions must not report the peer down")
        assertTrue(a.isConnectedTo(b) && b.isConnectedTo(a))
    }

    @Test
    fun concurrentInboundAndOutboundConnectionsConvergeOnOneSession() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        linked(a, b)
        val markA = a.events.size
        val markB = b.events.size
        val ab = attach(a, b)
        val ba = attach(b, a)
        settle()
        val openLinks = listOf(ab, ba).count { !it.link.dialerEnd.closed && !it.link.listenerEnd.closed }
        assertEquals(1, openLinks, "exactly one of two racing connections must survive")
        assertEquals(0, a.disconnectsAfter(markA))
        assertEquals(0, b.disconnectsAfter(markB))
        assertTrue(queue(a, b, "after the race"))
        settle(5_000)
        assertEquals(1, b.storedMessagesFrom(a))
        settle(3 * 60_000)
        assertTrue(a.isConnectedTo(b) && b.isConnectedTo(a))
    }

    @Test
    fun aLateCallbackFromAReplacedSessionDoesNotTouchTheNewSession() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        val first = linked(a, b)
        val (preferred, other) = preferredDialer(a, b)
        val markO = other.events.size
        first.link.dialerEnd.held.value = true
        first.link.listenerEnd.held.value = true
        attach(preferred, other)
        settle()
        first.link.dialerEnd.held.value = false
        first.link.listenerEnd.held.value = false
        settle(5_000)
        assertEquals(0, other.disconnectsAfter(markO), "the old session ending late must not report the peer down")
        assertTrue(other.isConnectedTo(preferred))
        assertTrue(queue(preferred, other, "on the new session"))
        settle(5_000)
        assertEquals(1, other.storedMessagesFrom(preferred))
    }

    @Test
    fun aMessageSentIntoADeadSessionIsDeliveredExactlyOnceAfterReconnect() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        val (preferred, other) = preferredDialer(a, b)
        val first = linked(a, b, stampsLocalWrites = true)
        first.link.dialerEnd.held.value = true
        first.listenerJob.cancel()
        runCurrent()
        assertTrue(queue(preferred, other, "into the void"))
        settle(75_000)
        assertFalse(preferred.isConnectedTo(other), "the dead session must be detected before the reconnect")
        attach(preferred, other)
        settle(5_000)
        assertEquals(1, other.storedMessagesFrom(preferred))
        settle(5_000)
        assertEquals(1, other.storedMessagesFrom(preferred))
    }

    @Test
    fun duplicateAcknowledgementsDoNotDisturbTheSession() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        val (preferred, other) = preferredDialer(a, b)
        val first = linked(a, b)
        val mark = preferred.events.size
        assertTrue(queue(preferred, other, "acknowledge me"))
        settle(5_000)
        assertEquals(1, other.storedMessagesFrom(preferred))
        val acks = first.link.dialerEnd.received.filter { FrameCodec.decode(it)?.type == RecordType.ACK }
        assertTrue(acks.isNotEmpty(), "the receiver must acknowledge the message")
        repeat(3) { acks.forEach { first.link.inject(toDialerSide = true, frame = it) } }
        settle(5_000)
        assertEquals(0, preferred.disconnectsAfter(mark))
        assertTrue(preferred.events.drop(mark).none { it is SyncEngine.SyncEvent.SendFailed })
        assertTrue(preferred.isConnectedTo(other))
        assertTrue(queue(preferred, other, "still flowing"))
        settle(5_000)
        assertEquals(2, other.storedMessagesFrom(preferred))
    }

    @Test
    fun retiringAnEngineCannotBeUndoneByALateStart() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        linked(a, b)
        a.engine.retire()
        assertFalse(a.isConnectedTo(b))
        a.engine.resumeAccepting()
        val mark = a.events.size
        attach(b, a)
        settle()
        assertEquals(0, a.connectsAfter(mark))
        assertFalse(a.isConnectedTo(b))
    }

    @Test
    fun noAuthenticatedSessionIsAcceptedWhileLocked() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        linked(a, b)
        a.engine.stopAccepting()
        runCurrent()
        assertFalse(a.isConnectedTo(b))
        val markA = a.events.size
        val attempt = attach(b, a)
        settle()
        assertEquals(0, a.connectsAfter(markA), "a locked engine must not accept an authenticated session")
        assertFalse(a.isConnectedTo(b))
        assertTrue(attempt.link.dialerEnd.closed || attempt.link.listenerEnd.closed)
        a.engine.resumeAccepting()
        attach(b, a)
        settle()
        assertTrue(a.isConnectedTo(b), "unlocking must allow sessions again")
    }

    @Test
    fun aHandshakeThatCompletesAfterTheLockDoesNotInstallASession() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        linked(a, b)
        a.engine.stopAccepting()
        runCurrent()
        val markA = a.events.size
        val link = LivenessLink({ testScheduler.currentTime }, a.name, b.name, false)
        a.engine.resumeAccepting()
        backgroundScope.launch { a.engine.handleConnection(a.identity, link.dialerEnd, outbound = true) }
        runCurrent()
        a.engine.stopAccepting()
        backgroundScope.launch { b.engine.handleConnection(b.identity, link.listenerEnd, outbound = false) }
        settle()
        assertEquals(0, a.connectsAfter(markA), "a handshake finishing after the lock must not install a session")
        assertFalse(a.isConnectedTo(b))
        assertTrue(link.dialerEnd.closed)
    }

    private suspend fun TestScope.interrupted(a: LivenessNode, b: LivenessNode, lock: suspend () -> Unit): LivenessLink {
        val link = LivenessLink({ testScheduler.currentTime }, a.name, b.name, false)
        backgroundScope.launch { a.engine.handleConnection(a.identity, link.dialerEnd, outbound = true) }
        runCurrent()
        lock()
        backgroundScope.launch { b.engine.handleConnection(b.identity, link.listenerEnd, outbound = false) }
        settle()
        return link
    }

    @Test
    fun aHandshakeCutOffByTheLockLeavesTheStoredContactUntouched() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        linked(a, b)
        val contact = assertNotNull(a.peerContact(b))
        listOf<suspend () -> Unit>({ a.engine.stopAccepting() }, { a.engine.retire() }).forEach { lock ->
            a.engine.stopAccepting()
            runCurrent()
            a.engine.resumeAccepting()
            a.contacts.markSeen(contact.id, 1L)
            interrupted(a, b, lock)
            assertEquals(1L, a.peerContact(b)?.lastSeen, "a handshake that outlives the lock must not write")
        }
    }

    @Test
    fun aHandshakeCutOffByTheLockSurvivesAClosedDatabase() = runTest {
        val a = node("alpha")
        val b = node("bravo")
        linked(a, b)
        a.engine.stopAccepting()
        runCurrent()
        a.engine.resumeAccepting()
        val link = interrupted(a, b) {
            a.engine.retire()
            a.close()
        }
        assertTrue(link.dialerEnd.closed)
    }

    @Test
    fun anUnfinishedHandshakeIsClosedByTheLockWithoutWaitingForThePeer() = runTest {
        listOf<suspend (SyncEngine) -> Unit>({ it.stopAccepting() }, { it.retire() }).forEachIndexed { index, lock ->
            val a = node("alpha$index")
            val inbound = LivenessLink({ testScheduler.currentTime }, "silent", a.name, false)
            val outbound = LivenessLink({ testScheduler.currentTime }, a.name, "silent", false)
            val results = mutableListOf<Boolean>()
            backgroundScope.launch { results += a.engine.handleConnection(a.identity, inbound.listenerEnd) }
            backgroundScope.launch { results += a.engine.handleConnection(a.identity, outbound.dialerEnd, outbound = true) }
            runCurrent()
            assertFalse(inbound.listenerEnd.closed || outbound.dialerEnd.closed)
            lock(a.engine)
            runCurrent()
            assertTrue(inbound.listenerEnd.closed && outbound.dialerEnd.closed, "a silent peer must not hold the link open past the lock")
            assertEquals(listOf(false, false), results)
        }
    }
}

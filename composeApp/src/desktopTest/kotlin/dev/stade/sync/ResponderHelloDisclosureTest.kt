package dev.stade.sync

import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import dev.stade.contact.ContactManager
import dev.stade.contact.HandshakeService
import dev.stade.crypto.RatchetSessions
import dev.stade.crypto.platformCrypto
import dev.stade.crypto.platformPq
import dev.stade.db.StadeDb
import dev.stade.identity.LocalIdentity
import dev.stade.identity.StadeId
import dev.stade.message.MessageManager
import dev.stade.stadium.StadiumManager
import dev.stade.transport.Connection
import dev.stade.transport.ExpectedPeer
import dev.stade.vanish.VanishManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.job
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import java.util.Collections
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

internal val helloCrypto = platformCrypto()
internal val helloPq = platformPq()
internal val helloJson = Json { ignoreUnknownKeys = true }

internal class HelloWireEnd(
    private val outgoing: Channel<ByteArray>,
    private val incoming: Channel<ByteArray>,
    override val remoteAddress: String
) : Connection {
    @Volatile var closed = false
    val sent = Collections.synchronizedList(mutableListOf<ByteArray>())
    override suspend fun send(frame: ByteArray) {
        if (closed) throw IllegalStateException("closed")
        sent += frame
        outgoing.send(frame)
    }
    override suspend fun receive(): ByteArray? = if (closed) null else incoming.receiveCatching().getOrNull()
    override suspend fun close() {
        closed = true
        incoming.close()
        outgoing.close()
    }
}

internal class HelloWire(dialerAddress: String, listenerAddress: String) {
    private val toListener = Channel<ByteArray>(Channel.UNLIMITED)
    private val toDialer = Channel<ByteArray>(Channel.UNLIMITED)
    val dialer = HelloWireEnd(toListener, toDialer, listenerAddress)
    val listener = HelloWireEnd(toDialer, toListener, dialerAddress)
}

internal fun syntheticIdentity(name: String): LocalIdentity {
    val sign = helloCrypto.generateSigningKeyPair()
    val dh = helloCrypto.generateAgreementKeyPair()
    val kem = helloPq.generateMlKemKeyPair()
    val dsa = helloPq.generateMlDsaKeyPair()
    return LocalIdentity(
        id = StadeId.derive(sign.publicKey, dsa.publicKey, helloCrypto::hash),
        nickname = name,
        publicSigningKey = sign.publicKey, privateSigningKey = sign.privateKey,
        publicHandshakeKey = dh.publicKey, privateHandshakeKey = dh.privateKey,
        publicMlKemKey = kem.publicKey, privateMlKemKey = kem.privateKey,
        publicMlDsaKey = dsa.publicKey, privateMlDsaKey = dsa.privateKey,
        createdAt = 0L
    )
}

internal class HelloNode(
    name: String,
    val identity: LocalIdentity = syntheticIdentity(name),
    existing: JdbcSqliteDriver? = null
) {
    val driver = existing ?: JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY)
    val db: StadeDb
    val contacts: ContactManager
    val messages: MessageManager
    val engine: SyncEngine
    val stadiums: StadiumManager
    val events = Collections.synchronizedList(mutableListOf<SyncEngine.SyncEvent>())

    init {
        if (existing == null) StadeDb.Schema.create(driver)
        db = StadeDb(driver)
        contacts = ContactManager(db, helloCrypto)
        messages = MessageManager(db, helloCrypto)
        stadiums = StadiumManager(db, helloCrypto)
        engine = SyncEngine(
            helloCrypto, helloPq, contacts, messages, RatchetSessions(helloCrypto, helloPq, contacts),
            Outbox(db, helloCrypto), HandshakeService(helloCrypto, helloPq), VanishManager(db, messages),
            stadiumManager = stadiums
        )
        if (existing == null) db.stadeDbQueries.insertIdentity(
            identity.id, identity.nickname, identity.publicSigningKey, identity.privateSigningKey,
            identity.publicHandshakeKey, identity.privateHandshakeKey,
            identity.publicMlKemKey, identity.privateMlKemKey,
            identity.publicMlDsaKey, identity.privateMlDsaKey, identity.createdAt, null
        )
    }

    fun connectedEvents(): Int = synchronized(events) { events.count { it is SyncEngine.SyncEvent.ContactConnected } }

    fun connectedTo(other: HelloNode): Boolean {
        val contact = contacts.findByStadeId(other.identity.id) ?: return false
        return engine.isConnected(contact.id)
    }
}

class ResponderHelloDisclosureTest {
    private val nodes = mutableListOf<HelloNode>()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    @AfterTest
    fun tearDown() {
        runBlocking { scope.coroutineContext.job.cancelAndJoin() }
        nodes.forEach { runCatching { it.driver.close() } }
    }

    private fun node(name: String) = HelloNode(name).also { created ->
        nodes += created
        scope.launch { created.engine.events.collect { created.events += it } }
    }

    private fun helloFrame(identity: LocalIdentity, claimedId: String = identity.id, reAdd: Boolean = false, version: Int = 5): ByteArray {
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

    private fun helloSentBy(end: HelloWireEnd): HelloPayload? = end.sent.toList().firstNotNullOfOrNull { frame ->
        FrameCodec.decode(frame)?.takeIf { it.type == RecordType.HELLO }?.let {
            helloJson.decodeFromString(HelloPayload.serializer(), it.payload.decodeToString())
        }
    }

    private fun probe(responder: HelloNode, frames: List<ByteArray>, watchMs: Long = 2_000): HelloWireEnd = runBlocking {
        val wire = HelloWire("tor://prober.onion:5901", "tor://responder.onion:5901")
        val job = scope.launch { responder.engine.handleConnection(responder.identity, wire.listener) }
        frames.forEach { frame -> runCatching { wire.dialer.send(frame) } }
        withTimeoutOrNull(watchMs) { job.join() }
        job.cancel()
        wire.listener
    }

    private fun pair(dialer: HelloNode, listener: HelloNode, waitMs: Long = 30_000): Boolean = runBlocking {
        val wire = HelloWire("tor://${dialer.identity.nickname}.onion:5901", "tor://${listener.identity.nickname}.onion:5901")
        scope.launch { dialer.engine.handleConnection(dialer.identity, wire.dialer, outbound = true) }
        scope.launch { listener.engine.handleConnection(listener.identity, wire.listener) }
        withTimeoutOrNull(waitMs) {
            while (!(dialer.connectedTo(listener) && listener.connectedTo(dialer))) delay(25)
            true
        } ?: false
    }

    private fun expect(dialer: HelloNode, listener: HelloNode) {
        val target = listener.identity
        dialer.engine.expectedPeerProvider = { ExpectedPeer(target.id, target.publicSigningKey, target.publicMlDsaKey) }
    }

    private fun befriend(a: HelloNode, b: HelloNode) {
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

    @Test
    fun `a silent prober receives nothing from the responder`() {
        val responder = node("responder")
        val listener = probe(responder, emptyList())
        assertTrue(listener.sent.isEmpty(), "the responder must not speak before the dialer's HELLO")
    }

    @Test
    fun `an unknown peer gets no HELLO while no invite is open`() {
        val responder = node("responder")
        val listener = probe(responder, listOf(helloFrame(syntheticIdentity("stranger"))))
        assertEquals(null, helloSentBy(listener))
        assertTrue(listener.closed)
    }

    @Test
    fun `a peer claiming a known contact id with other keys gets no HELLO`() {
        val responder = node("responder")
        val friend = node("friend")
        befriend(friend, responder)
        val forged = helloFrame(syntheticIdentity("forger"), claimedId = friend.identity.id)
        val listener = probe(responder, listOf(forged))
        assertEquals(null, helloSentBy(listener))
    }

    @Test
    fun `a stopped responder gets no HELLO out even to a known contact`() {
        val responder = node("responder")
        val friend = node("friend")
        befriend(friend, responder)
        runBlocking { responder.engine.stopAccepting() }
        val listener = probe(responder, listOf(helloFrame(friend.identity)))
        assertEquals(null, helloSentBy(listener))
    }

    @Test
    fun `a forgotten contact without a re-add request gets no HELLO`() {
        val responder = node("responder")
        val friend = node("friend")
        befriend(friend, responder)
        val stored = assertNotNull(responder.contacts.findByStadeId(friend.identity.id))
        runBlocking { responder.engine.forgetContact(stored.id) }
        responder.engine.invitesOpenProvider = { true }
        val listener = probe(responder, listOf(helloFrame(friend.identity)))
        assertEquals(null, helloSentBy(listener))
    }

    @Test
    fun `a forgotten contact that the responder re-adds reconnects`() {
        val responder = node("responder")
        val friend = node("friend")
        befriend(friend, responder)
        val stored = assertNotNull(responder.contacts.findByStadeId(friend.identity.id))
        runBlocking { responder.engine.forgetContact(stored.id) }
        responder.engine.markReAdd(friend.identity.id)
        assertTrue(pair(friend, responder), "a re-add started by the responder must accept the dialer")
    }

    @Test
    fun `a stranger dialing during a re-add for someone else gets no HELLO`() {
        val responder = node("responder")
        responder.engine.markReAdd(syntheticIdentity("someone").id)
        val listener = probe(responder, listOf(helloFrame(syntheticIdentity("stranger"))))
        assertEquals(null, helloSentBy(listener))
    }

    @Test
    fun `a different protocol version from a stranger gets no HELLO`() {
        val responder = node("responder")
        responder.engine.invitesOpenProvider = { true }
        val listener = probe(responder, listOf(helloFrame(syntheticIdentity("future"), version = 6)))
        assertEquals(null, helloSentBy(listener))
    }

    @Test
    fun `a replayed public identity of a known contact gets a HELLO but cannot authenticate`() {
        val responder = node("responder")
        val friend = node("friend")
        befriend(friend, responder)
        val connectedBefore = responder.connectedEvents()
        val listener = probe(responder, listOf(helloFrame(friend.identity)), watchMs = 3_000)
        assertNotNull(helloSentBy(listener), "the known-contact claim is not authenticated before the responder HELLO")
        assertFalse(responder.connectedTo(friend))
        assertEquals(connectedBefore, responder.connectedEvents())
    }

    @Test
    fun `an invited newcomer pairs while the invite window is open`() {
        val responder = node("responder")
        val newcomer = node("newcomer")
        responder.engine.invitesOpenProvider = { true }
        expect(newcomer, responder)
        assertTrue(pair(newcomer, responder))
    }

    @Test
    fun `a known contact reconnects with the invite window closed`() {
        val responder = node("responder")
        val friend = node("friend")
        befriend(friend, responder)
        assertTrue(pair(friend, responder), "an authenticated contact must reconnect without an invite")
    }

    @Test
    fun `the responder can still dial its known contact`() {
        val responder = node("responder")
        val friend = node("friend")
        befriend(friend, responder)
        assertTrue(pair(responder, friend))
    }

    @Test
    fun `a responder that speaks first like v26 still completes the handshake`() {
        val legacy = node("legacy")
        val current = node("current")
        befriend(current, legacy)
        val connected = runBlocking {
            val wire = HelloWire("tor://current.onion:5901", "tor://legacy.onion:5901")
            scope.launch { current.engine.handleConnection(current.identity, wire.dialer, outbound = true) }
            scope.launch { legacy.engine.handleConnection(legacy.identity, wire.listener, outbound = true) }
            withTimeoutOrNull(30_000) {
                while (!(current.connectedTo(legacy) && legacy.connectedTo(current))) delay(25)
                true
            } ?: false
        }
        assertTrue(connected, "a responder that sends HELLO immediately must stay compatible")
    }

    @Test
    fun `simultaneous dials in both directions connect without deadlock`() {
        val a = node("alpha")
        val b = node("bravo")
        befriend(a, b)
        val connected = runBlocking {
            val first = HelloWire("tor://alpha.onion:5901", "tor://bravo.onion:5901")
            val second = HelloWire("tor://bravo.onion:5901", "tor://alpha.onion:5901")
            scope.launch { a.engine.handleConnection(a.identity, first.dialer, outbound = true) }
            scope.launch { b.engine.handleConnection(b.identity, first.listener) }
            scope.launch { b.engine.handleConnection(b.identity, second.dialer, outbound = true) }
            scope.launch { a.engine.handleConnection(a.identity, second.listener) }
            withTimeoutOrNull(30_000) {
                while (!(a.connectedTo(b) && b.connectedTo(a))) delay(25)
                true
            } ?: false
        }
        assertTrue(connected)
    }
}

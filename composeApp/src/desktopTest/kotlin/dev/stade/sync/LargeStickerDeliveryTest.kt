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
import dev.stade.message.encodeStickerBody
import dev.stade.transport.Connection
import dev.stade.stadium.PendingStadiumJoin
import dev.stade.stadium.StadiumManager
import dev.stade.vanish.VanishManager
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Runnable
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.test.runTest
import kotlinx.datetime.Clock
import kotlin.coroutines.CoroutineContext
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

private val crypto = platformCrypto()
private val pq = platformPq()

private class WirePipe {
    val aToB = Channel<ByteArray>(Channel.UNLIMITED)
    val bToA = Channel<ByteArray>(Channel.UNLIMITED)
}

private class WireEnd(
    private val outbound: Channel<ByteArray>,
    private val inbound: Channel<ByteArray>,
    override val remoteAddress: String
) : Connection {
    @Volatile var closed = false
    @Volatile var largestSent = 0
    override suspend fun send(frame: ByteArray) {
        if (closed) throw IllegalStateException("closed")
        if (frame.size > largestSent) largestSent = frame.size
        outbound.send(frame)
    }
    override suspend fun receive(): ByteArray? = if (closed) null else inbound.receive()
    override suspend fun close() { closed = true }
}

private class SlowWork(private val pauseMs: Long) : CoroutineDispatcher() {
    override fun dispatch(context: CoroutineContext, block: Runnable) {
        Dispatchers.Default.dispatch(context, Runnable {
            Thread.sleep(pauseMs)
            block.run()
        })
    }
}

private data class Delivery(
    val linked: Boolean,
    val queued: Boolean,
    val arrived: Boolean,
    val stillUp: Boolean,
    val largestFrame: Int,
    val linkMs: Long,
    val arrivalMs: Long
) {
    val delivered: Boolean get() = queued && arrived
    override fun toString() =
        "linked=$linked queued=$queued arrived=$arrived sessionAlive=$stillUp largestFrame=$largestFrame linkMs=$linkMs arrivalMs=$arrivalMs"
}

private class Node(val name: String, handshakeWork: CoroutineContext = Dispatchers.Default) {
    val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY)
    val db: StadeDb
    val contacts: ContactManager
    val messages: MessageManager
    val engine: SyncEngine
    val stadiums: StadiumManager
    val identity: LocalIdentity

    init {
        StadeDb.Schema.create(driver)
        db = StadeDb(driver)
        contacts = ContactManager(db, crypto, handshakeWork)
        messages = MessageManager(db, crypto)
        val vanish = VanishManager(db, messages)
        val ratchet = RatchetSessions(crypto, pq, contacts)
        val outbox = Outbox(db, crypto)
        stadiums = StadiumManager(db, crypto)
        engine = SyncEngine(
            crypto, pq, contacts, messages, ratchet, outbox, HandshakeService(crypto, pq), vanish,
            stadiumManager = stadiums
        )
        val sign = crypto.generateSigningKeyPair()
        val dh = crypto.generateAgreementKeyPair()
        val kem = pq.generateMlKemKeyPair()
        val dsa = pq.generateMlDsaKeyPair()
        identity = LocalIdentity(
            id = StadeId.derive(sign.publicKey, dsa.publicKey, crypto::hash),
            nickname = name,
            publicSigningKey = sign.publicKey, privateSigningKey = sign.privateKey,
            publicHandshakeKey = dh.publicKey, privateHandshakeKey = dh.privateKey,
            publicMlKemKey = kem.publicKey, privateMlKemKey = kem.privateKey,
            publicMlDsaKey = dsa.publicKey, privateMlDsaKey = dsa.privateKey,
            createdAt = Clock.System.now().toEpochMilliseconds()
        )
        db.stadeDbQueries.insertIdentity(
            identity.id, identity.nickname, identity.publicSigningKey, identity.privateSigningKey,
            identity.publicHandshakeKey, identity.privateHandshakeKey,
            identity.publicMlKemKey, identity.privateMlKemKey,
            identity.publicMlDsaKey, identity.privateMlDsaKey, identity.createdAt, null
        )
    }

    fun close() = driver.close()
}

class LargeStickerDeliveryTest {

    private val nodes = mutableListOf<Node>()

    @AfterTest
    fun tearDown() {
        nodes.forEach { runCatching { it.close() } }
    }

    @Test
    fun declinedReaddPreservesExistingContactAndRatchet() = runTest {
        val guest = Node("guest").also { nodes += it }
        val host = Node("host").also { nodes += it }
        host.engine.invitesOpenProvider = { false }
        val root = ByteArray(32) { 7 }
        val snapshot = byteArrayOf(8, 9)
        val existing = host.contacts.addFromHandshake(
            host.identity, "stored guest", guest.identity.publicSigningKey,
            guest.identity.publicHandshakeKey, guest.identity.publicMlKemKey,
            guest.identity.publicMlDsaKey, root, true
        )
        host.contacts.saveRatchet(existing.id, snapshot)

        val pipe = WirePipe()
        val guestEnd = WireEnd(pipe.aToB, pipe.bToA, "tor://host.onion:5901")
        val hostEnd = WireEnd(pipe.bToA, pipe.aToB, "tor://guest.onion:5901")
        val guestJob = launch { guest.engine.handleConnection(guest.identity, guestEnd, outbound = true) }
        try {
            assertEquals(false, host.engine.handleConnection(host.identity, hostEnd))
            val saved = assertNotNull(host.contacts.get(existing.id))
            assertContentEquals(root, saved.rootKey)
            assertContentEquals(snapshot, saved.ratchetState)
        } finally {
            guestJob.cancel()
        }
    }

    @Test
    fun stadiumJoinRequestRequiresAnOpenInviteWindow() = runTest {
        val guest = Node("guest").also { nodes += it }
        val host = Node("host").also { nodes += it }
        host.engine.invitesOpenProvider = { false }
        val stadium = host.stadiums.createStadium(host.identity.id, host.identity.id, "room")
        guest.stadiums.storePendingJoin(
            host.identity.id, PendingStadiumJoin(stadium.id, stadium.name, stadium.inviteToken)
        )
        val pipe = WirePipe()
        val guestEnd = WireEnd(pipe.aToB, pipe.bToA, "tor://host.onion:5901")
        val hostEnd = WireEnd(pipe.bToA, pipe.aToB, "tor://guest.onion:5901")
        val guestJob = launch { guest.engine.handleConnection(guest.identity, guestEnd, outbound = true) }
        try {
            assertEquals(false, host.engine.handleConnection(host.identity, hostEnd))
            assertNull(host.contacts.get(guest.identity.id))
        } finally {
            guestJob.cancel()
        }
    }

    @Test
    fun authenticatedStadiumClaimDoesNotAssignRemoteContactKind() = runBlocking {
        val guest = Node("guest").also { nodes += it }
        val host = Node("host").also { nodes += it }
        host.engine.invitesOpenProvider = { true }
        val stadium = host.stadiums.createStadium(host.identity.id, host.identity.id, "room")
        guest.stadiums.storePendingJoin(
            host.identity.id, PendingStadiumJoin(stadium.id, stadium.name, stadium.inviteToken)
        )
        val pipe = WirePipe()
        val guestEnd = WireEnd(pipe.aToB, pipe.bToA, "tor://host.onion:5901")
        val hostEnd = WireEnd(pipe.bToA, pipe.aToB, "tor://guest.onion:5901")
        val guestJob = launch { guest.engine.handleConnection(guest.identity, guestEnd, outbound = true) }
        val hostJob = launch { host.engine.handleConnection(host.identity, hostEnd) }
        try {
            val kinds = withTimeoutOrNull(20_000) {
                while (true) {
                    val hostKind = host.contacts.get(guest.identity.id)?.kind
                    val guestKind = guest.contacts.get(host.identity.id)?.kind
                    if (hostKind != null && guestKind != null) return@withTimeoutOrNull hostKind to guestKind
                    delay(20)
                }
                null
            }
            assertEquals(0 to 1, kinds)
        } finally {
            guestJob.cancel()
            hostJob.cancel()
        }
    }

    private fun gif(size: Int): ByteArray {
        val out = ByteArray(size)
        "GIF89a".encodeToByteArray().copyInto(out, 0)
        for (i in 6 until size) out[i] = ((i * 31) and 0xff).toByte()
        return out
    }

    private suspend fun deliver(
        scope: CoroutineScope,
        gifSize: Int,
        handshakeWork: CoroutineContext = Dispatchers.Default
    ): Delivery {
        val a = Node("alice", handshakeWork).also { nodes += it }
        val b = Node("bob", handshakeWork).also { nodes += it }
        a.engine.invitesOpenProvider = { true }
        b.engine.invitesOpenProvider = { true }
        val pipe = WirePipe()
        val endA = WireEnd(pipe.aToB, pipe.bToA, "tor://bob.onion:5901")
        val endB = WireEnd(pipe.bToA, pipe.aToB, "tor://alice.onion:5901")

        val jobs = mutableListOf<Job>()
        jobs += scope.launch { a.engine.handleConnection(a.identity, endA, outbound = true) }
        jobs += scope.launch { b.engine.handleConnection(b.identity, endB, outbound = false) }

        val linkStarted = System.nanoTime()
        val linked = withTimeoutOrNull(20_000) {
            while (a.engine.connectedContacts.value.isEmpty() ||
                b.engine.connectedContacts.value.isEmpty()
            ) delay(20)
            true
        } ?: false
        val linkMs = (System.nanoTime() - linkStarted) / 1_000_000
        if (!linked) {
            jobs.forEach { it.cancel() }
            return Delivery(false, false, false, false, endA.largestSent, linkMs, 0)
        }

        val contactB = a.contacts.findByStadeId(b.identity.id)
        assertNotNull(contactB, "alice must know bob after the handshake")

        val body = encodeStickerBody(gif(gifSize))
        val queued = a.engine.queueOutgoing(
            a.identity, contactB, a.messages.newId(), body,
            Clock.System.now().toEpochMilliseconds()
        )

        val arrivalStarted = System.nanoTime()
        val arrived = withTimeoutOrNull(30_000) {
            while (b.db.stadeDbQueries.selectMessages(a.identity.id).executeAsList().isEmpty()) delay(25)
            true
        } ?: false
        val arrivalMs = (System.nanoTime() - arrivalStarted) / 1_000_000

        val stillUp = a.engine.connectedContacts.value.isNotEmpty() &&
            b.engine.connectedContacts.value.isNotEmpty()
        jobs.forEach { it.cancel() }
        return Delivery(true, queued, arrived, stillUp, endA.largestSent, linkMs, arrivalMs)
    }

    @Test
    fun aStickerArrivesWhenTheContactWriteRunsOnASlowThread() = runBlocking {
        val result = deliver(this, 40_000, SlowWork(250))
        println("slow contact write: $result")
        assertTrue(result.linked, "the session must link when the contact write takes real time: $result")
        assertTrue(result.delivered, "the sticker must arrive when the contact write takes real time: $result")
        assertTrue(result.stillUp, "the session must survive when the contact write takes real time: $result")
    }

    @Test
    fun aSmallStickerIsDeliveredAndTheSessionSurvives() = runBlocking {
        val result = deliver(this, 40_000)
        println("small sticker: $result")
        assertTrue(result.delivered, "a small sticker must arrive: $result")
        assertTrue(result.stillUp, "the session must survive a small sticker: $result")
    }

    @Test
    fun aFullSizeStickerIsDeliveredAndTheSessionSurvives() = runBlocking {
        val result = deliver(this, dev.stade.message.MAX_ATTACHMENT_BYTES)
        println("full sticker: $result")
        assertTrue(result.stillUp, "sending a full-size sticker must not drop the connection: $result")
        assertTrue(result.delivered, "a full-size sticker must arrive: $result")
    }
}

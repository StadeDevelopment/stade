package dev.stade.sync

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.db.SqlPreparedStatement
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
import dev.stade.vanish.VanishManager
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.datetime.Clock
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

private val receiveCrypto = platformCrypto()
private val receivePq = platformPq()

private class InterruptibleDriver(private val delegate: SqlDriver) : SqlDriver by delegate {
    @Volatile private var trigger: String? = null
    @Volatile private var interruption: () -> Throwable = { IllegalStateException("session sealed") }
    @Volatile var sealed = false
        private set
    @Volatile var interrupted = false
        private set

    fun interruptAt(statementStart: String, failure: () -> Throwable) {
        interruption = failure
        trigger = statementStart
    }

    fun unlock() {
        trigger = null
        sealed = false
    }

    override fun execute(
        identifier: Int?,
        sql: String,
        parameters: Int,
        binders: (SqlPreparedStatement.() -> Unit)?
    ): QueryResult<Long> {
        val statement = sql.replace(Regex("\\s+"), " ").trim()
        val armed = trigger
        if (sealed) throw IllegalStateException("session sealed")
        if (armed != null && statement.startsWith(armed)) {
            trigger = null
            sealed = true
            interrupted = true
            throw interruption()
        }
        return delegate.execute(identifier, sql, parameters, binders)
    }
}

private class ReceivePipe {
    val aToB = Channel<ByteArray>(Channel.UNLIMITED)
    val bToA = Channel<ByteArray>(Channel.UNLIMITED)
}

private class ReceiveEnd(
    private val outbound: Channel<ByteArray>,
    private val inbound: Channel<ByteArray>,
    override val remoteAddress: String,
    private val dropAcks: () -> Boolean = { false }
) : dev.stade.transport.Connection {
    @Volatile var closed = false
    override suspend fun send(frame: ByteArray) {
        if (closed) throw IllegalStateException("closed")
        if (dropAcks() && FrameCodec.decode(frame)?.type == RecordType.ACK) return
        outbound.send(frame)
    }
    override suspend fun receive(): ByteArray? = if (closed) null else inbound.receive()
    override suspend fun close() { closed = true }
}

private class ReceiveNode(val name: String) {
    val driver = InterruptibleDriver(JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY))
    val db: StadeDb
    val identity: LocalIdentity
    lateinit var contacts: ContactManager
    lateinit var messages: MessageManager
    lateinit var outbox: Outbox
    lateinit var engine: SyncEngine

    init {
        StadeDb.Schema.create(driver)
        db = StadeDb(driver)
        val sign = receiveCrypto.generateSigningKeyPair()
        val dh = receiveCrypto.generateAgreementKeyPair()
        val kem = receivePq.generateMlKemKeyPair()
        val dsa = receivePq.generateMlDsaKeyPair()
        identity = LocalIdentity(
            id = StadeId.derive(sign.publicKey, dsa.publicKey, receiveCrypto::hash),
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
        openSession()
    }

    fun openSession() {
        contacts = ContactManager(db, receiveCrypto)
        messages = MessageManager(db, receiveCrypto)
        outbox = Outbox(db, receiveCrypto)
        engine = SyncEngine(
            receiveCrypto, receivePq, contacts, messages, RatchetSessions(receiveCrypto, receivePq, contacts), outbox,
            HandshakeService(receiveCrypto, receivePq), VanishManager(db, messages)
        )
        engine.invitesOpenProvider = { true }
    }

    fun lockAndUnlock() {
        driver.unlock()
        openSession()
    }

    fun incoming(from: ReceiveNode): List<String> =
        db.stadeDbQueries.selectMessages(from.identity.id).executeAsList().filter { it.direction == "IN" }.map { it.body }

    fun close() = driver.close()
}

class ReceiveCommitAtomicityTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val alice = ReceiveNode("alice")
    private val bob = ReceiveNode("bob")
    @Volatile private var bobDropsAcks = false

    @AfterTest
    fun tearDown() {
        scope.cancel()
        runCatching { alice.close() }
        runCatching { bob.close() }
    }

    private suspend fun connect(): List<Job> {
        val pipe = ReceivePipe()
        val aliceEnd = ReceiveEnd(pipe.aToB, pipe.bToA, "tor://bob.onion:5901")
        val bobEnd = ReceiveEnd(pipe.bToA, pipe.aToB, "tor://alice.onion:5901") { bobDropsAcks }
        val jobs = listOf(
            scope.launch { alice.engine.handleConnection(alice.identity, aliceEnd, outbound = true) },
            scope.launch { bob.engine.handleConnection(bob.identity, bobEnd, outbound = false) }
        )
        val linked = withTimeoutOrNull(20_000) {
            while (alice.engine.connectedContacts.value.isEmpty() || bob.engine.connectedContacts.value.isEmpty()) delay(20)
            true
        }
        assertEquals(true, linked, "the synthetic peers must connect")
        return jobs
    }

    private suspend fun disconnect(jobs: List<Job>) = jobs.forEach { it.cancelAndJoin() }

    private suspend fun waitUntil(condition: () -> Boolean): Boolean =
        withTimeoutOrNull(15_000) {
            while (!condition()) delay(25)
            true
        } ?: false

    private fun aliceOutboxForBob(): List<String> {
        val contact = assertNotNull(alice.contacts.findByStadeId(bob.identity.id))
        return alice.outbox.pendingIds(contact.id)
    }

    private suspend fun send(body: String) {
        val contact = assertNotNull(alice.contacts.findByStadeId(bob.identity.id))
        assertTrue(alice.engine.queueOutgoing(alice.identity, contact, alice.messages.newId(), body, Clock.System.now().toEpochMilliseconds()))
    }

    private fun interruptedDelivery(statementStart: String, failure: () -> Throwable) = runBlocking {
        val first = connect()
        bob.driver.interruptAt(statementStart, failure)
        send("synthetic message")
        assertTrue(waitUntil { bob.driver.interrupted }, "the receiver must reach the interruption point")
        delay(300)
        assertEquals(1, aliceOutboxForBob().size, "no ACK may confirm a message the receiver has not stored")
        assertEquals(emptyList(), bob.incoming(alice), "a sealed session must not show the message")
        disconnect(first)

        bob.lockAndUnlock()
        val second = connect()
        assertTrue(waitUntil { aliceOutboxForBob().isEmpty() }, "the sender must get an ACK after the retry")
        assertEquals(listOf("synthetic message"), bob.incoming(alice), "the retried message must be stored exactly once")
        disconnect(second)
    }

    @Test
    fun lockWhileTheRatchetStateIsWrittenKeepsTheMessage() =
        interruptedDelivery("UPDATE Contact SET ratchetState") { IllegalStateException("session sealed") }

    @Test
    fun lockAfterTheRatchetStepBeforeTheEnvelopeMarkKeepsTheMessage() =
        interruptedDelivery("INSERT OR IGNORE INTO ProcessedEnvelope") { IllegalStateException("session sealed") }

    @Test
    fun lockAfterTheEnvelopeMarkBeforeTheMessageInsertKeepsTheMessage() =
        interruptedDelivery("INSERT INTO Message") { IllegalStateException("session sealed") }

    @Test
    fun cancellationAfterTheRatchetStepBeforeTheEnvelopeMarkKeepsTheMessage() =
        interruptedDelivery("INSERT OR IGNORE INTO ProcessedEnvelope") { CancellationException("receiver cancelled") }

    @Test
    fun cancellationBeforeTheMessageInsertKeepsTheMessage() =
        interruptedDelivery("INSERT INTO Message") { CancellationException("receiver cancelled") }

    @Test
    fun aLostAckLeadsToOneStoredCopyAfterTheRetry() = runBlocking {
        val first = connect()
        bobDropsAcks = true
        send("synthetic message")
        assertTrue(waitUntil { bob.incoming(alice).isNotEmpty() })
        delay(300)
        assertEquals(1, aliceOutboxForBob().size)
        disconnect(first)

        bobDropsAcks = false
        bob.lockAndUnlock()
        val second = connect()
        assertTrue(waitUntil { aliceOutboxForBob().isEmpty() }, "the retry must be acknowledged")
        assertEquals(listOf("synthetic message"), bob.incoming(alice), "the retry must not create a duplicate")
        disconnect(second)
    }
}

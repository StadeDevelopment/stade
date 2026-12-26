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
import dev.stade.group.GRP_JOIN_PREFIX
import dev.stade.group.GRP_MSG_PREFIX
import dev.stade.group.PendingJoinData
import dev.stade.group.GroupManager
import dev.stade.message.MessageManager
import dev.stade.message.encodeProfileBody
import dev.stade.message.encodeReactionBody
import dev.stade.message.encodeVanishStartBody
import dev.stade.stadium.STD_MSG_PREFIX
import dev.stade.stadium.StadiumManager
import dev.stade.vanish.VanishManager
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.job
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

    @Volatile private var hideNextProcessedEnvelope = false

    fun hideNextProcessedEnvelopeRead() {
        hideNextProcessedEnvelope = true
    }

    override fun <R> executeQuery(
        identifier: Int?,
        sql: String,
        mapper: (app.cash.sqldelight.db.SqlCursor) -> QueryResult<R>,
        parameters: Int,
        binders: (SqlPreparedStatement.() -> Unit)?
    ): QueryResult<R> {
        if (hideNextProcessedEnvelope && sql.contains("FROM ProcessedEnvelope WHERE messageId")) {
            val processed = delegate.executeQuery(null, sql, { cursor ->
                QueryResult.Value(cursor.next().value && (cursor.getLong(0) ?: 0L) > 0L)
            }, parameters, binders).value
            if (processed) {
                hideNextProcessedEnvelope = false
                return delegate.executeQuery(null, "SELECT 0", mapper, 0, null)
            }
        }
        return delegate.executeQuery(identifier, sql, mapper, parameters, binders)
    }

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
    private val dropAcks: () -> Boolean = { false },
    private val repeatMessages: () -> Boolean = { false }
) : dev.stade.transport.Connection {
    @Volatile var closed = false
    override suspend fun send(frame: ByteArray) {
        if (closed) throw IllegalStateException("closed")
        val type = FrameCodec.decode(frame)?.type
        if (dropAcks() && type == RecordType.ACK) return
        outbound.send(frame)
        if (repeatMessages() && (type == RecordType.MESSAGE || type == RecordType.MESSAGE_BIN)) outbound.send(frame)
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
    lateinit var groups: GroupManager
    lateinit var stadiums: StadiumManager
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
        groups = GroupManager(db, receiveCrypto, receivePq)
        stadiums = StadiumManager(db, receiveCrypto)
        engine = SyncEngine(
            receiveCrypto, receivePq, contacts, messages, RatchetSessions(receiveCrypto, receivePq, contacts), outbox,
            HandshakeService(receiveCrypto, receivePq), VanishManager(db, messages), groups, stadiums
        )
        engine.invitesOpenProvider = { true }
    }

    fun lockAndUnlock() {
        driver.unlock()
        openSession()
    }

    fun pendingFollowUps(): Long =
        driver.executeQuery(null, "SELECT COUNT(*) FROM PendingFollowUp", { cursor ->
            QueryResult.Value(if (cursor.next().value) cursor.getLong(0) ?: 0L else 0L)
        }, 0, null).value

    fun incoming(from: ReceiveNode): List<String> =
        db.stadeDbQueries.selectMessages(from.identity.id).executeAsList().filter { it.direction == "IN" }.map { it.body }

    fun close() = driver.close()
}

class ReceiveCommitAtomicityTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val alice = ReceiveNode("alice")
    private val bob = ReceiveNode("bob")
    @Volatile private var bobDropsAcks = false
    @Volatile private var aliceRepeatsMessages = false

    @AfterTest
    fun tearDown() {
        runBlocking { scope.coroutineContext.job.cancelAndJoin() }
        runCatching { alice.close() }
        runCatching { bob.close() }
    }

    private suspend fun connect(): List<Job> {
        val pipe = ReceivePipe()
        val aliceEnd = ReceiveEnd(pipe.aToB, pipe.bToA, "tor://bob.onion:5901", repeatMessages = { aliceRepeatsMessages })
        val bobEnd = ReceiveEnd(pipe.bToA, pipe.aToB, "tor://alice.onion:5901", dropAcks = { bobDropsAcks })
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

    private suspend fun send(body: String): String {
        val contact = assertNotNull(alice.contacts.findByStadeId(bob.identity.id))
        val id = alice.messages.newId()
        assertTrue(alice.engine.queueOutgoing(alice.identity, contact, id, body, Clock.System.now().toEpochMilliseconds()))
        return id
    }

    private fun interruptedEffect(
        statementStart: String,
        failure: () -> Throwable,
        prepare: suspend () -> String,
        applied: () -> Boolean
    ) = runBlocking {
        val first = connect()
        val body = prepare()
        assertTrue(waitUntil { aliceOutboxForBob().isEmpty() }, "the preparation must be delivered")
        bob.driver.interruptAt(statementStart, failure)
        send(body)
        assertTrue(waitUntil { bob.driver.interrupted }, "the receiver must reach the interruption point")
        delay(300)
        assertEquals(1, aliceOutboxForBob().size, "no ACK may confirm an effect the receiver has not stored")
        assertTrue(!applied(), "a sealed session must not apply the effect")
        disconnect(first)

        bob.lockAndUnlock()
        val second = connect()
        assertTrue(waitUntil { aliceOutboxForBob().isEmpty() }, "the sender must get an ACK after the retry")
        assertTrue(applied(), "the retried effect must be stored")
        disconnect(second)
    }

    private val sealedSession: () -> Throwable = { IllegalStateException("session sealed") }
    private val cancelledReceiver: () -> Throwable = { CancellationException("receiver cancelled") }

    private fun reactionScenario(failure: () -> Throwable) {
        var target = ""
        interruptedEffect("INSERT OR REPLACE INTO MessageReaction", failure, {
            target = send("synthetic message")
            encodeReactionBody(target, true, "+")
        }) { bob.db.stadeDbQueries.selectReactionsForMessage(target).executeAsList().size == 1 }
    }

    @Test
    fun lockBeforeAReactionIsStoredKeepsTheReaction() = reactionScenario(sealedSession)

    @Test
    fun cancellationBeforeAReactionIsStoredKeepsTheReaction() = reactionScenario(cancelledReceiver)

    @Test
    fun lockBeforeAProfileUpdateIsStoredKeepsTheUpdate() =
        interruptedEffect("UPDATE Contact SET bio", sealedSession, { encodeProfileBody("synthetic bio", "busy") }) {
            bob.contacts.get(alice.identity.id)?.bio == "synthetic bio"
        }

    @Test
    fun lockBeforeAVanishSessionIsStoredKeepsTheSession() {
        val now = Clock.System.now().toEpochMilliseconds()
        interruptedEffect("INSERT INTO VanishSession", sealedSession, { encodeVanishStartBody("synthetic-session", now, 60_000) }) {
            bob.db.stadeDbQueries.selectVanishSessionsForContact(alice.identity.id).executeAsList().size == 1
        }
    }

    @Test
    fun lockBeforeAGroupMessageIsStoredKeepsTheMessage() {
        var groupId = ""
        interruptedEffect("INSERT INTO GroupMessage", sealedSession, {
            val group = bob.groups.createGroup(bob.identity.id, bob.identity.id, "synthetic group")
            bob.groups.addMember(group.id, alice.identity.id)
            groupId = group.id
            GRP_MSG_PREFIX + group.id + ":" + alice.identity.id + "\nsynthetic group message"
        }) { bob.db.stadeDbQueries.selectGroupMessages(groupId).executeAsList().size == 1 }
    }

    @Test
    fun lockBeforeAStadiumBroadcastIsStoredKeepsTheBroadcast() {
        val stadiumId = "5ad1a0000000000000000000000000aa"
        interruptedEffect("INSERT INTO StadiumMessage", sealedSession, {
            bob.db.stadeDbQueries.insertStadium(stadiumId, bob.identity.id, "synthetic stadium", alice.identity.id, 0L, "token", 2L, 0L)
            STD_MSG_PREFIX + stadiumId + ":2\nsynthetic broadcast"
        }) { bob.db.stadeDbQueries.selectStadiumMessages(stadiumId).executeAsList().size == 1 }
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
    fun aMessageOnAFirstLinkArrivesEvenWhenEveryAckIsLost() = runBlocking {
        bobDropsAcks = true
        val first = connect()
        send("synthetic message")
        assertTrue(waitUntil { bob.incoming(alice).isNotEmpty() }, "a lost ACK must not hold messages back on a working link")
        disconnect(first)
    }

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

    private fun interruptedFollowUp(prepare: suspend () -> String, delivered: () -> Boolean) = runBlocking {
        val first = connect()
        val body = prepare()
        bob.driver.interruptAt("INSERT INTO Outbox", sealedSession)
        send(body)
        assertTrue(waitUntil { bob.driver.interrupted }, "the receiver must reach the reply")
        delay(300)
        disconnect(first)

        bob.lockAndUnlock()
        val second = connect()
        assertTrue(waitUntil { delivered() }, "a committed effect must still send its required reply")
        disconnect(second)
    }

    @Test
    fun lockAfterAJoinCommitsStillWelcomesTheJoiner() {
        var groupId = ""
        interruptedFollowUp({
            val group = bob.groups.createGroup(bob.identity.id, bob.identity.id, "synthetic group")
            groupId = group.id
            alice.groups.storePendingJoin(bob.identity.id, PendingJoinData(group.id, group.name, group.inviteToken))
            GRP_JOIN_PREFIX + group.id + ":" + group.inviteToken
        }) { alice.groups.getGroup(groupId) != null }
        assertTrue(bob.groups.isMember(groupId, alice.identity.id))
        assertEquals(0L, bob.pendingFollowUps(), "a delivered reply must leave no pending work")
    }

    @Test
    fun aDuplicateSeenAfterItsCommitIsAcknowledgedNotReportedAsUndecryptable() = runBlocking {
        val failures = java.util.concurrent.atomic.AtomicInteger()
        val watcher = scope.launch {
            bob.engine.events.collect { if (it is SyncEngine.SyncEvent.DecryptFailed) failures.incrementAndGet() }
        }
        val first = connect()
        aliceRepeatsMessages = true
        bob.driver.hideNextProcessedEnvelopeRead()
        send("synthetic message")
        assertTrue(waitUntil { aliceOutboxForBob().isEmpty() }, "the message must be acknowledged")
        delay(500)
        assertEquals(listOf("synthetic message"), bob.incoming(alice), "the duplicate must not be stored twice")
        assertEquals(0, failures.get(), "a duplicate of a committed envelope is not a decryption failure")
        disconnect(first)
        watcher.cancel()
    }
}

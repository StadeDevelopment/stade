package dev.stade.sync

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlCursor
import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.db.SqlPreparedStatement
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import dev.stade.contact.Contact
import dev.stade.contact.ContactManager
import dev.stade.contact.HandshakeService
import dev.stade.crypto.RatchetSessions
import dev.stade.db.DriverFactory
import dev.stade.db.SessionBoundDriver
import dev.stade.db.SessionGate
import dev.stade.db.StadeDb
import dev.stade.group.GroupChatService
import dev.stade.group.GroupInfo
import dev.stade.group.GroupManager
import dev.stade.message.ChatService
import dev.stade.message.MessageManager
import dev.stade.stadium.StadiumManager
import dev.stade.transport.ExpectedPeer
import dev.stade.vanish.VanishManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File
import java.nio.file.Files
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

private val LAB_KEY = "5a".repeat(32)

internal class FaultyDriver(private val delegate: SqlDriver) : SqlDriver by delegate {
    val failures = Collections.synchronizedList(mutableListOf<String>())
    @Volatile private var trigger: String? = null
    @Volatile private var remaining = 0

    val injected: Boolean get() = trigger != null && remaining == 0

    fun failAt(statementStart: String, times: Int = 1) {
        remaining = times
        trigger = statementStart
    }

    @Volatile private var pause: Pause? = null

    class Pause(val statementStart: String, var countdown: Int) {
        val reached = CountDownLatch(1)
        val resumed = CountDownLatch(1)
    }

    fun pauseAt(statementStart: String, occurrence: Int): Pause = Pause(statementStart, occurrence).also { pause = it }

    private fun waitIfPaused(sql: String) {
        val armed = pause ?: return
        if (!sql.replace(Regex("\\s+"), " ").trim().startsWith(armed.statementStart)) return
        armed.countdown -= 1
        if (armed.countdown > 0) return
        pause = null
        armed.reached.countDown()
        check(armed.resumed.await(60, TimeUnit.SECONDS))
    }

    override fun <R> executeQuery(
        identifier: Int?,
        sql: String,
        mapper: (SqlCursor) -> QueryResult<R>,
        parameters: Int,
        binders: (SqlPreparedStatement.() -> Unit)?
    ): QueryResult<R> = noting(sql) {
        waitIfPaused(sql)
        delegate.executeQuery(identifier, sql, mapper, parameters, binders)
    }

    override fun execute(
        identifier: Int?,
        sql: String,
        parameters: Int,
        binders: (SqlPreparedStatement.() -> Unit)?
    ): QueryResult<Long> = noting(sql) {
        val armed = trigger
        if (armed != null && remaining > 0 && sql.replace(Regex("\\s+"), " ").trim().startsWith(armed)) {
            remaining -= 1
            throw IllegalStateException("synthetic storage failure")
        }
        delegate.execute(identifier, sql, parameters, binders)
    }

    private inline fun <T> noting(sql: String, block: () -> T): T =
        try {
            block()
        } catch (failure: Throwable) {
            failures += "${failure::class.simpleName}: ${failure.message} @ ${sql.replace(Regex("\\s+"), " ").take(60)}"
            throw failure
        }
}

internal class GroupNode(name: String, file: File?, private val scope: CoroutineScope) {
    val identity = syntheticIdentity(name)
    val driver = FaultyDriver(
        if (file == null) JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY).also { StadeDb.Schema.create(it) }
        else DriverFactory().create(file.absolutePath, LAB_KEY)
    )
    private val bound = if (file == null) null else SessionBoundDriver(driver, SessionGate())
    val db: StadeDb = bound?.database() ?: StadeDb(driver)
    val contacts = ContactManager(db, helloCrypto)
    val messages = MessageManager(db, helloCrypto)
    val groups = GroupManager(db, helloCrypto, helloPq)
    val stadiums = StadiumManager(db, helloCrypto)
    val outbox = Outbox(db, helloCrypto)
    private val vanish = VanishManager(db, messages)
    val engine = SyncEngine(
        helloCrypto, helloPq, contacts, messages, RatchetSessions(helloCrypto, helloPq, contacts),
        outbox, HandshakeService(helloCrypto, helloPq), vanish, groups, stadiums
    )
    val chat = ChatService(messages, engine, vanish)
    val groupChat = GroupChatService(groups, engine, contacts, helloCrypto)
    val address = "tor://$name.onion:5901"
    val expected = ConcurrentHashMap<String, ExpectedPeer>()

    init {
        db.stadeDbQueries.insertIdentity(
            identity.id, identity.nickname, identity.publicSigningKey, identity.privateSigningKey,
            identity.publicHandshakeKey, identity.privateHandshakeKey,
            identity.publicMlKemKey, identity.privateMlKemKey,
            identity.publicMlDsaKey, identity.privateMlDsaKey, identity.createdAt, null
        )
        engine.expectedPeerProvider = { expected[it] }
        engine.selfAddressesProvider = { listOf(address) }
        groupChat.start(identity, scope)
    }

    fun knows(other: GroupNode): Contact = assertNotNull(contacts.get(other.identity.id))

    fun texts(groupId: String): List<String> =
        db.stadeDbQueries.selectGroupMessages(groupId).executeAsList().map { it.body }

    fun incoming(from: GroupNode): List<String> =
        db.stadeDbQueries.selectMessages(from.identity.id).executeAsList().filter { it.direction == "IN" }.map { it.body }

    fun removals(groupId: String): Map<String, Long> =
        driver.executeQuery(null, "SELECT memberId, epoch FROM GroupRemoval WHERE groupId = '$groupId'", { cursor ->
            val rows = mutableMapOf<String, Long>()
            while (cursor.next().value) rows[cursor.getString(0)!!] = cursor.getLong(1)!!
            QueryResult.Value(rows.toMap())
        }, 0, null).value

    fun close() = bound?.close() ?: driver.close()
}

internal class GroupLab(private val sharedConnection: Boolean = false) {
    private val directory = Files.createTempDirectory("group-lab").toFile()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val nodes = mutableListOf<GroupNode>()
    private val links = mutableListOf<Job>()

    fun node(name: String): GroupNode =
        GroupNode(name, if (sharedConnection) null else File(directory, "$name.db"), scope).also { nodes += it }

    fun wire(dialer: GroupNode, listener: GroupNode): HelloWire {
        val wire = HelloWire(dialer.address, listener.address)
        links += scope.launch { dialer.engine.handleConnection(dialer.identity, wire.dialer, outbound = true) }
        links += scope.launch { listener.engine.handleConnection(listener.identity, wire.listener) }
        return wire
    }

    suspend fun connect(dialer: GroupNode, listener: GroupNode): HelloWire {
        val wire = wire(dialer, listener)
        assertTrue(
            eventually { dialer.engine.isConnected(listener.identity.id) && listener.engine.isConnected(dialer.identity.id) },
            "the synthetic peers must connect"
        )
        return wire
    }

    suspend fun befriend(dialer: GroupNode, listener: GroupNode): HelloWire {
        val target = listener.identity
        dialer.expected[listener.address] = ExpectedPeer(target.id, target.publicSigningKey, target.publicMlDsaKey)
        listener.engine.invitesOpenProvider = { true }
        val wire = connect(dialer, listener)
        listener.engine.invitesOpenProvider = { false }
        dialer.expected.remove(listener.address)
        return wire
    }

    suspend fun disconnect(a: GroupNode, b: GroupNode) {
        a.engine.disconnectContact(b.identity.id)
        b.engine.disconnectContact(a.identity.id)
        assertTrue(eventually { !a.engine.isConnected(b.identity.id) && !b.engine.isConnected(a.identity.id) })
    }

    suspend fun group(creator: GroupNode, vararg members: GroupNode): GroupInfo {
        val group = creator.groups.createGroup(creator.identity.id, creator.identity.id, "synthetic")
        creator.groups.setMemberIdentity(group.id, creator.groups.selfRosterEntry(creator.identity))
        members.forEach { invite(creator, it, group.id) }
        return group
    }

    suspend fun invite(creator: GroupNode, guest: GroupNode, groupId: String) {
        val group = assertNotNull(creator.groups.getGroup(groupId))
        val code = creator.groups.generateInviteLink(group.id, group.name, group.inviteToken, group.creatorStadeId)
        creator.groupChat.sendGroupInviteToContact(creator.identity, guest.identity.id, code)
    }

    suspend fun eventually(waitMs: Long = 15_000, condition: () -> Boolean): Boolean =
        withTimeoutOrNull(waitMs) {
            while (!condition()) delay(20)
            true
        } ?: condition()

    fun close() {
        runBlocking { scope.coroutineContext.job.cancelAndJoin() }
        nodes.forEach { runCatching { it.close() } }
        directory.deleteRecursively()
    }
}

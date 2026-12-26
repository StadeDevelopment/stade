package dev.stade.ui

import dev.stade.AppContainer
import dev.stade.BootContext
import dev.stade.contact.Contact
import dev.stade.db.DriverFactory
import dev.stade.group.GroupInfo
import dev.stade.identity.LocalIdentity
import dev.stade.security.UnlockOutcome
import dev.stade.security.Vault
import dev.stade.stadium.StadiumInfo
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

private const val SYNTHETIC_KEY = "5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a"

class ChatListSessionCloseTest {
    private class SyntheticVault(private val directory: File) : Vault {
        override fun isInitialized() = true
        override fun isUnlocked() = true
        override fun setup(password: String) {}
        override fun unlock(password: String): UnlockOutcome = UnlockOutcome.Success
        override fun verifyPassword(candidate: String): UnlockOutcome = UnlockOutcome.Success
        override fun tryAutoUnlock() = true
        override fun changePassword(currentPassword: String, newPassword: String) = false
        override fun hasDuressPin() = false
        override fun setDuressPin(pin: String) {}
        override fun isDuressPin(candidate: String) = false
        override fun clearDuressPin() {}
        override fun flushAndKeep() {}
        override fun <T> withFlushLock(block: () -> T): T = block()
        var keyClears = 0
        var cleanFlushes = 0
        override fun clearSessionKeys() { keyClears++ }
        override fun flushAndClose() { cleanFlushes++ }
        var onDestroyKeys: () -> Unit = {}
        override fun destroyKeys() { onDestroyKeys() }
        override fun wipe() {}
        override fun metaPath(): String = File(directory, "vault.meta").absolutePath
        override fun databasePath(): String = File(directory, "stade.db").absolutePath
        override fun databaseKey(): String = SYNTHETIC_KEY
        override fun hasLegacyEncryptedDatabase() = false
        override fun isScrambleKeypadEnabled() = false
        override fun setScrambleKeypadEnabled(enabled: Boolean) {}
        override fun sessionTimeoutSeconds() = 0
        override fun setSessionTimeoutSeconds(value: Int) {}
        override fun isScreenshotBlockingEnabled() = false
        override fun setScreenshotBlockingEnabled(enabled: Boolean) {}
        override fun failedAttempts() = 0
        override fun lockoutUntilMillis() = 0L
        override fun nowMillis() = System.currentTimeMillis()
    }

    private val directory: File = Files.createTempDirectory("chat-list-session").toFile()
    private val vault = SyntheticVault(directory)
    private val opened = mutableListOf<AppContainer>()

    @AfterTest
    fun cleanUp() {
        runBlocking { opened.forEach { runCatching { it.close() } } }
        directory.deleteRecursively()
    }

    private fun open(): AppContainer = AppContainer(DriverFactory(), vault).also { opened += it }

    private class Seeded(val owner: LocalIdentity, val contact: Contact, val group: GroupInfo, val stadium: StadiumInfo)

    private fun seed(container: AppContainer): Seeded {
        val owner = runBlocking { container.identities.create("synthetic-local") }
        val peer = runBlocking { container.identities.create("synthetic-peer") }
        val contact = runBlocking {
            container.contacts.addFromHandshake(
                owner, "Synthetic Peer", peer.publicSigningKey, peer.publicHandshakeKey,
                peer.publicMlKemKey, peer.publicMlDsaKey, ByteArray(32) { 7 }, true
            )
        }
        container.messages.saveOutgoing(contact.id, "synthetic direct body", 1_000)
        val group = container.groups.createGroup(owner.id, owner.stadeId, "Synthetic Group")
        container.groups.saveOutgoing("synthetic-group-message", group.id, owner.stadeId, "synthetic group body", 2_000)
        val stadium = container.stadiums.createStadium(owner.id, owner.stadeId, "Synthetic Stadium")
        container.stadiums.saveOutgoing("synthetic-stadium-message", stadium.id, "synthetic stadium body", 3_000)
        return Seeded(
            owner,
            container.chatListContacts(owner.id).single { it.id == contact.id },
            container.chatListGroups(owner.id).single(),
            container.chatListStadiums(owner.id).single()
        )
    }

    private fun AppContainer.readEveryChatListValue(seeded: Seeded) {
        val owner = seeded.owner
        chatListContacts(seeded.owner.id)
        chatListGroups(seeded.owner.id)
        chatListStadiums(seeded.owner.id)
        chatListPinned(seeded.owner.id)
        chatListArchived(seeded.owner.id)
        chatListAutoUnarchive()
        contactLastMessages(listOf(seeded.contact))
        groupLastMessages(listOf(seeded.group))
        stadiumLastMessages(listOf(seeded.stadium))
        contactRowLastMessage(seeded.contact.id)
        contactRowUnread(seeded.contact.id)
        val groupLast = groupRowLastMessage(seeded.group.id)
        groupRowUnread(seeded.group.id)
        groupRowPreview(seeded.group.id, groupLast, owner, dev.stade.ui.i18n.EnglishStrings)
    }

    @Test
    fun contactGroupAndStadiumPreviewsLoadWhileTheSessionIsOpen() {
        val container = open()
        val seeded = seed(container)
        assertEquals("synthetic direct body", container.contactLastMessages(listOf(seeded.contact)).single()?.body)
        assertEquals("synthetic group body", container.groupLastMessages(listOf(seeded.group)).single()?.body)
        assertEquals("synthetic stadium body", container.stadiumLastMessages(listOf(seeded.stadium)).single()?.body)
        assertEquals("synthetic direct body", container.contactRowLastMessage(seeded.contact.id)?.body)
        assertEquals("synthetic group body", container.groupRowLastMessage(seeded.group.id)?.body)
    }

    @Test
    fun anEmptyChatListYieldsSinglePlaceholderPreviews() {
        val container = open()
        assertEquals(listOf(null), container.contactLastMessages(emptyList()))
        assertEquals(listOf(null), container.groupLastMessages(emptyList()))
        assertEquals(listOf(null), container.stadiumLastMessages(emptyList()))
        assertTrue(container.chatListContacts("synthetic-empty-owner").isEmpty())
    }

    @Test
    fun chatListReadsAfterLockNeverReachTheClosedDatabase() {
        val container = open()
        val seeded = seed(container)
        runBlocking { container.close() }
        assertEquals(listOf(null), container.contactLastMessages(listOf(seeded.contact)))
        assertEquals(listOf(null), container.groupLastMessages(listOf(seeded.group)))
        assertEquals(listOf(null), container.stadiumLastMessages(listOf(seeded.stadium)))
        assertNull(container.contactRowLastMessage(seeded.contact.id))
        assertEquals(0L, container.contactRowUnread(seeded.contact.id))
        assertNull(container.groupRowLastMessage(seeded.group.id))
        assertEquals(0L, container.groupRowUnread(seeded.group.id))
        assertTrue(container.chatListContacts(seeded.owner.id).isEmpty())
        assertTrue(container.chatListGroups(seeded.owner.id).isEmpty())
        assertTrue(container.chatListStadiums(seeded.owner.id).isEmpty())
        assertTrue(container.chatListArchived(seeded.owner.id).isEmpty())
        assertTrue(container.chatListPinned(seeded.owner.id).isEmpty())
    }

    @Test
    fun aGroupPreviewComputedAfterLockDoesNotQueryMemberNames() {
        val container = open()
        val seeded = seed(container)
        val stale = container.groupRowLastMessage(seeded.group.id)!!.copy(isOwn = false, senderId = "synthetic-other")
        runBlocking { container.close() }
        assertNull(container.groupRowPreview(seeded.group.id, stale, seeded.owner, dev.stade.ui.i18n.EnglishStrings))
    }

    @Test
    fun previewRecompositionRacingTheLockNeverHitsAClosedDriver() {
        repeat(5) { round ->
            val container = open()
            val seeded = seed(container)
            val failures = CopyOnWriteArrayList<Throwable>()
            val running = AtomicBoolean(true)
            val started = CountDownLatch(4)
            val readers = List(4) {
                thread(name = "synthetic-recomposition-$round-$it") {
                    started.countDown()
                    while (running.get()) {
                        try {
                            container.readEveryChatListValue(seeded)
                        } catch (failure: Throwable) {
                            failures += failure
                            return@thread
                        }
                    }
                }
            }
            assertTrue(started.await(5, TimeUnit.SECONDS))
            Thread.sleep(20)
            runBlocking { container.close() }
            Thread.sleep(20)
            running.set(false)
            readers.forEach { it.join(5_000) }
            assertTrue(failures.isEmpty(), "round $round: ${failures.firstOrNull()}")
            directory.listFiles()?.forEach { it.delete() }
        }
    }

    @Test
    fun aPreviewFlowCollectedAfterLockEndsWithoutCrashingOrEmitting() {
        val container = open()
        val seeded = seed(container)
        runBlocking { container.close() }
        val crashes = CopyOnWriteArrayList<Throwable>()
        val emissions = CopyOnWriteArrayList<Any?>()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default + CoroutineExceptionHandler { _, failure -> crashes += failure })
        val job = scope.launch { container.messages.observeLastMessage(seeded.contact.id).collect { emissions += it } }
        runBlocking { withTimeout(5_000) { job.join() } }
        scope.cancel()
        assertTrue(crashes.isEmpty(), "stale preview flow crashed: ${crashes.firstOrNull()}")
        assertTrue(emissions.isEmpty())
    }

    @Test
    fun aReopenedSessionLoadsItsOwnPreviewsWhileTheOldOneStaysClosed() {
        val first = open()
        val seeded = seed(first)
        runBlocking { first.close() }
        val second = open()
        assertEquals("synthetic direct body", second.contactRowLastMessage(seeded.contact.id)?.body)
        assertEquals("synthetic group body", second.groupRowLastMessage(seeded.group.id)?.body)
        assertEquals("synthetic stadium body", second.stadiumLastMessages(listOf(seeded.stadium)).single()?.body)
        assertNull(first.contactRowLastMessage(seeded.contact.id))
        assertEquals("synthetic direct body", second.contactRowLastMessage(seeded.contact.id)?.body)
    }

    @Test
    fun rapidLockUnlockCyclesKeepPreviewsCorrectAndOldSessionsClosed() {
        val first = open()
        val seeded = seed(first)
        var previous = first
        repeat(6) {
            runBlocking { previous.close() }
            val next = open()
            assertNull(previous.contactRowLastMessage(seeded.contact.id))
            assertEquals("synthetic direct body", next.contactRowLastMessage(seeded.contact.id)?.body)
            assertEquals(listOf("synthetic group body"), next.groupLastMessages(listOf(seeded.group)).map { it?.body })
            previous = next
        }
    }

    @Test
    fun archivingStillWorksAndArchivedKeysAreNotReadAfterLock() {
        val container = open()
        val seeded = seed(container)
        container.archivedChats.setArchived(seeded.owner.id, seeded.contact.id, true)
        assertEquals(setOf(seeded.contact.id), container.chatListArchived(seeded.owner.id))
        runBlocking { container.close() }
        assertTrue(container.chatListArchived(seeded.owner.id).isEmpty())
        val reopened = open()
        assertEquals(setOf(seeded.contact.id), reopened.chatListArchived(seeded.owner.id))
    }

    @Test
    fun pendingTransactionPreventsCleanupAndReplacementUntilTheRealRelease() {
        val boot = BootContext(vault, DriverFactory(), { emptyList() })
        val first = boot.buildContainer().also { opened += it }
        first.db.transaction {
            runBlocking { boot.lockDown() }
            assertEquals(dev.stade.db.SessionReleaseOutcome.PENDING_ACTIVE_HOLDERS, first.databaseReleaseOutcome)
            assertEquals(1, vault.keyClears)
            assertEquals(0, vault.cleanFlushes)
            kotlin.test.assertFailsWith<dev.stade.db.DatabaseSessionClosedException> { boot.buildContainer() }
        }
        assertEquals(dev.stade.db.SessionReleaseOutcome.RELEASED, first.databaseReleaseOutcome)
        val next = boot.buildContainer().also { opened += it }
        runBlocking { boot.finishLock(first) }
        assertTrue(boot.activeContainer() === next)
        assertEquals(0, vault.cleanFlushes)
    }

    @Test
    fun lockingThroughBootContextKeepsAPendingOpenChatForTheNextSession() {
        val boot = BootContext(vault, DriverFactory(), { emptyList() })
        val first = boot.buildContainer().also { opened += it }
        val seeded = seed(first)
        first.pendingOpenChat.value = seeded.contact.id
        runBlocking { boot.lockDown() }
        assertNull(boot.activeContainer())
        assertNull(first.contactRowLastMessage(seeded.contact.id))
        val second = boot.buildContainer().also { opened += it }
        assertEquals(seeded.contact.id, second.pendingOpenChat.value)
        assertEquals("synthetic direct body", second.contactRowLastMessage(seeded.contact.id)?.body)
    }

    @Test
    fun theSessionClosedStateFlipsAtLockSoTheUnlockedUiIsDropped() {
        val container = open()
        seed(container)
        assertEquals(false, container.sessionClosed.value)
        runBlocking { container.close() }
        assertEquals(true, container.sessionClosed.value)
        assertTrue(container.isClosed)
    }

    @Test
    fun concurrentLockCallsReleaseTheDatabaseExactlyOnce() {
        val container = open()
        seed(container)
        val start = CountDownLatch(1)
        val failures = CopyOnWriteArrayList<Throwable>()
        val closers = List(3) {
            thread(name = "synthetic-concurrent-lock-$it") {
                start.await(5, TimeUnit.SECONDS)
                runCatching { runBlocking { container.close() } }.onFailure { failures += it }
            }
        }
        start.countDown()
        closers.forEach { it.join(10_000) }
        assertTrue(failures.isEmpty())
        assertEquals(dev.stade.db.SessionReleaseOutcome.RELEASED, container.databaseReleaseOutcome)
    }

    @Test
    fun writesAndGeneratedQueriesAfterTheLockAreRefusedAndNeverReachTheNextSession() {
        val container = open()
        val seeded = seed(container)
        runBlocking { container.close() }
        val lateWrite = runCatching { container.messages.saveOutgoing(seeded.contact.id, "synthetic late body", 9_000) }
        assertTrue(lateWrite.exceptionOrNull() is dev.stade.db.DatabaseSessionClosedException)
        val lateQuery = runCatching { container.db.stadeDbQueries.getKv("synthetic").executeAsOneOrNull() }
        assertTrue(lateQuery.exceptionOrNull() is dev.stade.db.DatabaseSessionClosedException)
        val next = open()
        assertEquals("synthetic direct body", next.contactRowLastMessage(seeded.contact.id)?.body)
    }

    @Test
    fun aPreviewFlowFromTheOldSessionIgnoresNotificationsFromTheNextSession() {
        val old = open()
        val seeded = seed(old)
        val emissions = CopyOnWriteArrayList<String?>()
        val crashes = CopyOnWriteArrayList<Throwable>()
        val firstEmission = CountDownLatch(1)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default + CoroutineExceptionHandler { _, failure -> crashes += failure })
        scope.launch {
            old.messages.observeLastMessage(seeded.contact.id).collect {
                emissions += it?.body
                firstEmission.countDown()
            }
        }
        assertTrue(firstEmission.await(5, TimeUnit.SECONDS))
        runBlocking { old.close() }
        val next = open()
        next.messages.saveOutgoing(seeded.contact.id, "synthetic next body", 10_000)
        assertEquals("synthetic next body", next.contactRowLastMessage(seeded.contact.id)?.body)
        runBlocking { kotlinx.coroutines.delay(200) }
        scope.cancel()
        assertTrue(crashes.isEmpty())
        assertEquals(listOf<String?>("synthetic direct body"), emissions.toList())
    }

    @Test
    fun wipingAllDataStillErasesTheDatabaseAndReleasesItOnce() {
        val container = open()
        val seeded = seed(container)
        runBlocking { container.wipeAllData() }
        assertEquals(dev.stade.db.SessionReleaseOutcome.RELEASED, container.databaseReleaseOutcome)
        assertTrue(container.sessionClosed.value)
        runBlocking { container.close() }
        val reopened = open()
        assertNull(reopened.contactRowLastMessage(seeded.contact.id))
        assertNull(reopened.groupRowLastMessage(seeded.group.id))
    }

    @Test
    fun wipingDestroysTheKeysBeforeWaitingForRunningWork() {
        val container = open()
        seed(container)
        val release = CountDownLatch(1)
        val started = CountDownLatch(1)
        val stuck = container.appScope.launch {
            started.countDown()
            release.await(30, TimeUnit.SECONDS)
        }
        assertTrue(started.await(5, TimeUnit.SECONDS))
        val stillWorking = CopyOnWriteArrayList<Boolean>()
        vault.onDestroyKeys = {
            stillWorking += !stuck.isCancelled
            release.countDown()
        }
        try {
            runBlocking { container.wipeAllData() }
        } finally {
            release.countDown()
        }
        assertEquals(listOf(true), stillWorking.toList())
    }

    @Test
    fun aSecuritySettingReadAfterTheLockIsAbsentRatherThanFalse() {
        val container = open()
        seed(container)
        container.secrets.setTransportsLockEnabled(true)
        assertEquals(true, container.openSessionRead { container.secrets.isTransportsLockEnabled() }?.value)
        runBlocking { container.close() }
        assertNull(container.openSessionRead { container.secrets.isTransportsLockEnabled() })
        assertNull(container.openSessionRead { container.contacts.get("synthetic-missing") })
    }

    @Test
    fun aNullEntityInAnOpenSessionIsDistinguishedFromAClosedSession() {
        val container = open()
        val read = container.openSessionRead { container.contacts.get("synthetic-missing") }
        assertTrue(read != null)
        assertNull(read.value)
    }

    @Test
    fun anInviteCreatedForAScreenAfterTheLockIsNeverIssued() {
        val container = open()
        val seeded = seed(container)
        runBlocking { container.close() }
        assertNull(container.openSessionRead { container.handshake.createInvite(seeded.owner, emptyList()) })
    }

    @Test
    fun quiescingRejectsNewUiWritesBeforeReleasingTheDatabase() {
        val container = open()
        container.secrets.setTransportsLockEnabled(false)
        val attempt = java.util.concurrent.atomic.AtomicReference<Throwable?>()
        val outcome = java.util.concurrent.atomic.AtomicReference<dev.stade.db.SessionReleaseOutcome>()
        container.appScope.launch(start = kotlinx.coroutines.CoroutineStart.UNDISPATCHED) {
            kotlinx.coroutines.suspendCancellableCoroutine<Unit> { waiting ->
                waiting.invokeOnCancellation {
                    outcome.set(container.databaseReleaseOutcome)
                    attempt.set(runCatching { container.secrets.setTransportsLockEnabled(true) }.exceptionOrNull())
                }
            }
        }
        runBlocking { container.close() }
        assertEquals(dev.stade.db.SessionReleaseOutcome.OPEN, outcome.get())
        kotlin.test.assertIs<dev.stade.db.DatabaseSessionClosedException>(attempt.get())
        assertEquals(dev.stade.db.SessionReleaseOutcome.RELEASED, container.databaseReleaseOutcome)
        assertEquals(false, open().secrets.isTransportsLockEnabled())
    }
}

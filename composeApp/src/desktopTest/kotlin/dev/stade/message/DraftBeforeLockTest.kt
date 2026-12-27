package dev.stade.message

import dev.stade.BootContext
import dev.stade.contact.Contact
import dev.stade.db.DriverFactory
import dev.stade.identity.LocalIdentity
import dev.stade.security.FileVault
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class DraftBeforeLockTest {
    private val root: File = Files.createTempDirectory("stade-draft-lock").toFile()
    private val vault = FileVault(root).apply { setup("123456") }
    private val boot = BootContext(vault, DriverFactory(), { emptyList() })
    private var container = boot.buildContainer()
    private val owner: LocalIdentity = runBlocking { container.identities.create("synthetic-local") }
    private val contact: Contact = runBlocking {
        val peer = container.identities.create("synthetic-peer")
        container.contacts.addFromHandshake(
            owner, "Synthetic Peer", peer.publicSigningKey, peer.publicHandshakeKey,
            peer.publicMlKemKey, peer.publicMlDsaKey, ByteArray(32) { 7 }, true
        )
    }
    private val places: Map<DraftScope, String> = mapOf(
        DraftScope.DIRECT to contact.id,
        DraftScope.GROUP to container.groups.createGroup(owner.id, owner.stadeId, "Synthetic").id.also { container.groups.addMember(it, contact.id) },
        DraftScope.STADIUM to container.stadiums.createStadium(owner.id, owner.stadeId, "Synthetic").id
    )

    @AfterTest
    fun close() {
        runBlocking { container.close() }
        root.deleteRecursively()
    }

    private fun reopen() {
        runBlocking { container.close() }
        container = boot.buildContainer()
    }

    private fun stored(scope: DraftScope, id: String) = loadDraft(container.db, scope, id)

    private fun openAll(stored: String, text: () -> String, loaded: Boolean = true) = places.forEach { (scope, id) ->
        saveDraft(container.db, scope, id, stored)
        container.drafts.open(scope, id, text).also { if (loaded) it.loaded() }
    }

    private fun assertStored(expected: String) = places.forEach { (scope, id) -> assertEquals(expected, stored(scope, id), "$scope") }

    @Test
    fun theLastWordsAreSavedWhenTheAppLocks() {
        openAll("synthetic", { "synthetic last words" })
        container.lockUserAccess()
        reopen()
        assertStored("synthetic last words")
    }

    @Test
    fun theOrdinaryLockSavesTheLastWords() {
        openAll("synthetic", { "synthetic last words" })
        runBlocking { boot.lockDown() }
        vault.unlock("123456")
        container = boot.buildContainer()
        assertStored("synthetic last words")
    }

    @Test
    fun aDraftClearedJustBeforeTheLockDoesNotReturn() {
        openAll("synthetic", { "" })
        container.lockUserAccess()
        reopen()
        assertStored("")
    }

    @Test
    fun aDraftThatWasNotLoadedYetIsKept() {
        openAll("synthetic", { "" }, loaded = false)
        container.lockUserAccess()
        reopen()
        assertStored("synthetic")
        places.forEach { (scope, id) -> container.drafts.open(scope, id) { "" }.close() }
        assertStored("synthetic")
    }

    @Test
    fun nothingIsWrittenOnceAWipeHasBegun() {
        openAll("synthetic", { "synthetic last words" })
        container.stopUserAccess()
        container.lockUserAccess()
        reopen()
        assertStored("synthetic")
        openAll("synthetic", { "synthetic last words" })
        container.drafts.discard()
        container.lockUserAccess()
        reopen()
        assertStored("synthetic")
    }

    @Test
    fun anErasureDoesNotReadTheOpenDraft() {
        var read = false
        openAll("synthetic", { read = true; "synthetic last words" })
        runBlocking { boot.eraseAccount(container) }
        container.lockUserAccess()
        assertFalse(read)
    }

    @Test
    fun aSentTextDoesNotReturnFromALateSave() {
        for ((scope, id) in places) {
            var text = "synthetic text"
            val draft = container.drafts.open(scope, id) { text }.also { it.loaded() }
            draft.save()
            assertEquals("synthetic text", stored(scope, id))
            text = ""
            assertTrue(runBlocking { container.composer.send(owner, scope, id, ComposerParts("synthetic text")) }.stored)
            draft.save()
            assertEquals("", stored(scope, id), "$scope")
        }
        container.lockUserAccess()
        reopen()
        assertStored("")
    }

    @Test
    fun aTextIsEitherSentOrKeptWhenTheLockMeetsTheSend() {
        repeat(30) { round ->
            val scope = DraftScope.entries[round % DraftScope.entries.size]
            val id = places.getValue(scope)
            val words = "synthetic $round"
            var text = words
            container.drafts.open(scope, id) { text }.loaded()
            val screen = CoroutineScope(Dispatchers.Default)
            text = ""
            val sending = screen.launch(start = CoroutineStart.UNDISPATCHED) {
                container.composer.send(owner, scope, id, ComposerParts(words))
            }
            if (round % 2 == 1) Thread.sleep((round % 7).toLong())
            container.lockUserAccess()
            runBlocking { sending.join() }
            reopen()
            runBlocking { container.composer.resume(owner) }
            val sent = when (scope) {
                DraftScope.DIRECT -> container.db.stadeDbQueries.selectMessages(id).executeAsList().size
                DraftScope.GROUP -> container.db.stadeDbQueries.selectGroupMessages(id).executeAsList().size
                DraftScope.STADIUM -> container.db.stadeDbQueries.selectStadiumMessages(id).executeAsList().size
            } - (sentBefore[scope] ?: 0)
            sentBefore[scope] = (sentBefore[scope] ?: 0) + sent
            assertEquals(if (sent == 1) "" else words, stored(scope, id), "$scope $round sent=$sent")
            saveDraft(container.db, scope, id, "")
        }
    }

    private val sentBefore = mutableMapOf<DraftScope, Int>()

    @Test
    fun aBusyDatabaseDoesNotHoldBackTheLock() {
        openAll("synthetic", { "synthetic last words" })
        val busy = CountDownLatch(1)
        val finish = CountDownLatch(1)
        val writer = thread {
            runCatching {
                container.db.transaction {
                    container.db.stadeDbQueries.putKv("synthetic.key", byteArrayOf(1))
                    busy.countDown()
                    finish.await()
                }
            }
        }
        busy.await()
        val started = System.nanoTime()
        container.lockUserAccess()
        val waited = (System.nanoTime() - started) / 1_000_000
        assertEquals(null, container.openSessionRead { 1 })
        finish.countDown()
        writer.join()
        assertTrue(waited < 1_500, "the lock waited $waited ms")
    }

    @Test
    fun everyLockSavesAndNoWipeDoes() {
        fun source(path: String) = File("src/$path").readText()
        val app = source("commonMain/kotlin/dev/stade/ui/StadeApp.kt")
        assertTrue("lockUserAccess()" in app.substringAfter("onLockRequested = {").substringBefore("onWipeRequested = {"))
        val wipe = app.substringAfter("onWipeRequested = {").substringBefore("wipeAllData()")
        assertTrue("stopUserAccess()" in wipe && "lockUserAccess" !in wipe)
        listOf(
            "commonMain/kotlin/dev/stade/BootContext.kt",
            "desktopMain/kotlin/dev/stade/Main.kt",
            "androidMain/kotlin/dev/stade/StadeApplication.kt",
            "androidMain/kotlin/dev/stade/service/StadeService.kt"
        ).forEach {
            assertTrue("lockUserAccess()" in source(it), it)
            assertFalse("stopUserAccess()" in source(it), it)
        }
        mapOf("ChatScreen" to "DIRECT", "GroupChatScreen" to "GROUP", "StadiumScreen" to "STADIUM").forEach { (screen, scope) ->
            val text = source("commonMain/kotlin/dev/stade/ui/screens/$screen.kt")
            assertTrue("KeepDraft(container, DraftScope.$scope," in text, screen)
            assertFalse("saveDraft(" in text, screen)
        }
    }
}

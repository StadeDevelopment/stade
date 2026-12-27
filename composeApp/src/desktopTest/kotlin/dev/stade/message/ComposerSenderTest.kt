package dev.stade.message

import androidx.compose.ui.platform.ClipboardManager
import androidx.compose.ui.text.AnnotatedString
import dev.stade.AppContainer
import dev.stade.BootContext
import dev.stade.contact.Contact
import dev.stade.db.DriverFactory
import dev.stade.identity.LocalIdentity
import dev.stade.security.FileVault
import dev.stade.ui.copyText
import dev.stade.vanish.VanishDuration
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import java.io.File
import java.nio.file.Files
import kotlin.random.Random
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class ComposerSenderTest {
    private val root: File = Files.createTempDirectory("stade-composer").toFile()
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
    private val album = ComposerParts(
        "synthetic caption", null, List(4) { Random(it).nextBytes(900_000) }, null, Random(9).nextBytes(4_000), 2_000
    )

    @AfterTest
    fun close() {
        runBlocking { container.close() }
        root.deleteRecursively()
    }

    private fun lockAndReopen() {
        container.stopUserAccess()
        runBlocking { container.close() }
        container = boot.buildContainer()
    }

    private fun lockAfterTheFirst(scope: DraftScope, id: String, stored: AppContainer.() -> Int) {
        val screen = CoroutineScope(Dispatchers.Default)
        runBlocking {
            val sending = screen.async { container.composer.send(owner, scope, id, album) }
            withTimeout(20_000) { while (container.stored() == 0) kotlinx.coroutines.delay(1) }
            container.stopUserAccess()
            screen.cancel()
            sending.join()
        }
        lockAndReopen()
        runBlocking { container.composer.resume(owner) }
    }

    private fun AppContainer.outboxIds() = db.stadeDbQueries.selectOutboxIds(contact.id).executeAsList()
        .map { db.stadeDbQueries.selectOutboxItem(it).executeAsOne().messageId }

    @Test
    fun everyPartIsSentOnceWhenTheAppLocksDuringASend() {
        lockAfterTheFirst(DraftScope.DIRECT, contact.id) { db.stadeDbQueries.selectMessages(contact.id).executeAsList().size }
        val rows = runBlocking { container.messages.observeMessages(contact.id).first() }
        assertEquals(List(4) { MessageType.IMAGE } + MessageType.VOICE, rows.map { it.type })
        assertEquals(listOf("synthetic caption", "", "", "", ""), rows.map { it.caption })
        assertTrue(album.images.zip(rows).all { (sent, row) -> sent.contentEquals(row.imageBytes()) })
        assertEquals(rows.map { it.id }.sorted(), container.outboxIds().sorted())
        runBlocking { container.composer.resume(owner) }
        assertEquals(5, runBlocking { container.messages.observeMessages(contact.id).first() }.size)
    }

    @Test
    fun aStadiumPostWithSeveralPartsSurvivesTheLock() {
        val stadium = container.stadiums.createStadium(owner.id, owner.stadeId, "Synthetic Stadium")
        lockAfterTheFirst(DraftScope.STADIUM, stadium.id) { db.stadeDbQueries.selectStadiumMessages(stadium.id).executeAsList().size }
        val rows = runBlocking { container.stadiums.observeMessages(stadium.id).first() }
        assertEquals(List(4) { MessageType.IMAGE } + MessageType.VOICE, rows.map { it.type })
    }

    @Test
    fun aGroupMessageWithSeveralPartsSurvivesTheLock() {
        val group = container.groups.createGroup(owner.id, owner.stadeId, "Synthetic Group")
        container.groups.addMember(group.id, contact.id)
        lockAfterTheFirst(DraftScope.GROUP, group.id) { db.stadeDbQueries.selectGroupMessages(group.id).executeAsList().size }
        val rows = runBlocking { container.groups.observeMessages(group.id).first() }
        assertEquals(List(4) { MessageType.IMAGE } + MessageType.VOICE, rows.map { it.type })
        assertEquals(rows.map { it.id }.toSet(), container.outboxIds().toSet())
    }

    @Test
    fun leavingTheScreenDoesNotStopASend() {
        val screen = CoroutineScope(Dispatchers.Default)
        val started = CompletableDeferred<Unit>()
        runBlocking {
            val sending = screen.async {
                started.complete(Unit)
                container.composer.send(owner, DraftScope.DIRECT, contact.id, album)
            }
            started.await()
            withTimeout(20_000) { while (container.messages.lastMessage(contact.id) == null) kotlinx.coroutines.delay(1) }
            screen.cancel()
            sending.join()
            withTimeout(20_000) { container.messages.observeMessages(contact.id).first { it.size == 5 } }
        }
    }

    @Test
    fun aSentDraftDoesNotReturnWhenTheAppLocksAtOnce() {
        for (scope in DraftScope.entries) {
            val id = when (scope) {
                DraftScope.DIRECT -> contact.id
                DraftScope.GROUP -> container.groups.createGroup(owner.id, owner.stadeId, "Synthetic").id.also { container.groups.addMember(it, contact.id) }
                DraftScope.STADIUM -> container.stadiums.createStadium(owner.id, owner.stadeId, "Synthetic").id
            }
            saveDraft(container.db, scope, id, "synthetic text")
            val outcome = runBlocking { container.composer.send(owner, scope, id, ComposerParts("synthetic text")) }
            assertTrue(outcome.stored)
            assertEquals(emptyList(), outcome.failed)
            lockAndReopen()
            assertEquals("", loadDraft(container.db, scope, id), "$scope")
        }
        saveDraft(container.db, DraftScope.DIRECT, contact.id, "synthetic plan")
        assertTrue(runBlocking { container.composer.schedule(contact.id, "synthetic plan", null, Long.MAX_VALUE) })
        lockAndReopen()
        assertEquals("", loadDraft(container.db, DraftScope.DIRECT, contact.id))
    }

    @Test
    fun aMessageThatCannotBeStoredIsReportedAndKeepsItsDraft() {
        saveDraft(container.db, DraftScope.DIRECT, contact.id, "synthetic text")
        container.stopUserAccess()
        assertFalse(runBlocking { container.composer.schedule(contact.id, "synthetic text", null, Long.MAX_VALUE) })
        assertFalse(runBlocking { container.composer.send(owner, DraftScope.DIRECT, contact.id, ComposerParts("synthetic text")) }.stored)
        lockAndReopen()
        runBlocking { container.composer.resume(owner) }
        assertEquals("synthetic text", loadDraft(container.db, DraftScope.DIRECT, contact.id))
        assertEquals(null, container.messages.lastMessage(contact.id))
        assertEquals(0L, container.scheduledMessages.countForContact(contact.id))
    }

    @Test
    fun partsLeftForARemovedChatOrAnEndedVanishSessionAreDropped() {
        fun leaveUnsent() {
            val session = container.vanish.currentSessionLocked(contact.id)?.sessionId
            val header = "{\"ownerId\":\"${owner.id}\",\"scope\":\"DIRECT\",\"conversationId\":\"${contact.id}\",\"messageId\":\"left\",\"kind\":\"TEXT\"" +
                (session?.let { ",\"vanishSessionId\":\"$it\"" } ?: "") + "}\nsynthetic"
            container.db.stadeDbQueries.putKv("send.part.1", header.encodeToByteArray())
        }
        fun left() = container.db.stadeDbQueries.selectKvKeysPrefixed("send.part.%").executeAsList()
        container.vanish.startSessionLocked(contact.id, VanishDuration.ONE_HOUR, System.currentTimeMillis())
        leaveUnsent()
        container.vanish.cancelCurrentSessionLocked(contact.id)
        runBlocking { container.composer.resume(owner) }
        assertEquals(emptyList(), left())
        assertEquals(null, container.messages.lastMessage(contact.id))
        leaveUnsent()
        container.contacts.removeFromView(contact.id)
        runBlocking { container.composer.resume(owner) }
        assertEquals(emptyList(), left())
        assertEquals(null, container.messages.lastMessage(contact.id))
    }

    private val controlLikeTexts = listOf(
        "STADE_TYP_V1:1", "STADE_IMG_V1:x", "STADE_RPL_V1:1:ab", "STADE_PAD_V1:x", "STADE_VTG_V1:x",
        "STDX:0", "GRPR:x", "\u0002GRPK:a:b", "\u0002GRPL:a", "CTUP:hello", "\u0002K:x"
    )

    private fun conversation(scope: DraftScope): String = when (scope) {
        DraftScope.DIRECT -> contact.id
        DraftScope.GROUP -> container.groups.createGroup(owner.id, owner.stadeId, "Synthetic").id.also { container.groups.addMember(it, contact.id) }
        DraftScope.STADIUM -> container.stadiums.createStadium(owner.id, owner.stadeId, "Synthetic").id
    }

    private fun storedBodies(scope: DraftScope, id: String): List<String> = when (scope) {
        DraftScope.DIRECT -> container.db.stadeDbQueries.selectMessages(id).executeAsList().map { it.body }
        DraftScope.GROUP -> container.db.stadeDbQueries.selectGroupMessages(id).executeAsList().map { it.body }
        DraftScope.STADIUM -> container.db.stadeDbQueries.selectStadiumMessages(id).executeAsList().map { it.body }
    }

    @Test
    fun typedTextThatLooksLikeAControlLineStaysTextInEveryScope() {
        for (scope in DraftScope.entries) {
            val id = conversation(scope)
            controlLikeTexts.forEach {
                assertEquals(emptyList(), runBlocking { container.composer.send(owner, scope, id, ComposerParts(it)) }.failed)
            }
            assertEquals(controlLikeTexts.map { "\u200B$it" }.toSet(), storedBodies(scope, id).toSet(), "$scope")
            assertEquals(controlLikeTexts.size, storedBodies(scope, id).size, "$scope")
        }
    }

    @Test
    fun aTypedReplyIsMarkedInsideTheReply() {
        for (scope in listOf(DraftScope.DIRECT, DraftScope.GROUP)) {
            val id = conversation(scope)
            runBlocking { container.composer.send(owner, scope, id, ComposerParts("STADE_TYP_V1:1", "parent")) }
            assertEquals(listOf(encodeReplyBody("parent", "\u200BSTADE_TYP_V1:1")), storedBodies(scope, id), "$scope")
        }
    }

    @Test
    fun mediaCaptionsAndPlainTextAreNeverMarked() {
        for (scope in DraftScope.entries) {
            val id = conversation(scope)
            val image = byteArrayOf(1, 2, 3)
            val video = byteArrayOf(4, 5)
            val voice = byteArrayOf(6)
            val parts = ComposerParts("STDX:0", null, listOf(image), video, voice, 2_000)
            runBlocking {
                container.composer.send(owner, scope, id, parts)
                container.composer.send(owner, scope, id, ComposerParts("plain"))
                container.composer.send(owner, scope, id, ComposerParts("\u200BSTDX:0"))
            }
            val expected = setOf(
                encodeImageBody(image, "STDX:0"), encodeVideoBody(video), encodeVoiceBody(voice, 2_000), "plain", "\u200BSTDX:0"
            )
            assertEquals(expected, storedBodies(scope, id).toSet(), "$scope")
        }
    }

    @Test
    fun stickersAndDirectMediaCallsAreNeverMarked() {
        val group = checkNotNull(container.groups.getGroup(conversation(DraftScope.GROUP)))
        val stadium = checkNotNull(container.stadiums.getStadium(conversation(DraftScope.STADIUM)))
        val bytes = byteArrayOf(1, 2, 3)
        runBlocking {
            container.chat.sendSticker(owner, contact, bytes)
            container.groupChat.sendSticker(owner, group.id, bytes)
            container.stadiumChat.postSticker(owner, stadium, bytes)
        }
        val ids = listOf(DraftScope.DIRECT to contact.id, DraftScope.GROUP to group.id, DraftScope.STADIUM to stadium.id)
        ids.forEach { (scope, id) -> assertEquals(listOf(encodeStickerBody(bytes)), storedBodies(scope, id), "$scope") }
    }

    @Test
    fun previewsAndSearchResultsShowTheTextAsTyped() {
        assertEquals("STADE_IMG_V1:x", previewBody("\u200BSTADE_IMG_V1:x", "photo"))
        assertEquals("STDX:0", previewBody(encodeReplyBody("parent", "\u200BSTDX:0"), "photo"))
        assertEquals("\u200Bplain", previewBody("\u200Bplain", "photo"))
        val id = conversation(DraftScope.GROUP)
        runBlocking { container.composer.send(owner, DraftScope.GROUP, id, ComposerParts("STADE_IMG_V1:needle")) }
        assertEquals(listOf("STADE_IMG_V1:needle"), container.groups.searchMessages(owner.id, "needle").map { it.snippet })
    }

    @Test
    fun aCopiedMessageIsTheTextAsTyped() {
        var held = ""
        val clipboard = object : ClipboardManager {
            override fun getText(): AnnotatedString? = null
            override fun setText(annotatedString: AnnotatedString) {
                held = annotatedString.text
            }
        }
        for ((stored, copied) in listOf("\u200BSTADE_IMG_V1:x" to "STADE_IMG_V1:x", "\u200Bplain" to "\u200Bplain", "plain" to "plain")) {
            clipboard.copyText(stored)
            assertEquals(copied, held)
        }
    }
}

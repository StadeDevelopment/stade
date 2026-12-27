package dev.stade

import dev.stade.db.DriverFactory
import dev.stade.security.FileVault
import dev.stade.ui.CopiedText
import kotlinx.coroutines.runBlocking
import java.io.File
import java.nio.file.Files
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class AccountErasureTest {
    private val root: File = Files.createTempDirectory("stade-erasure").toFile()
    private val sources = File("src").takeIf { it.isDirectory } ?: File("composeApp/src")

    @AfterTest
    fun cleanUp() {
        root.deleteRecursively()
    }

    private fun boot(vault: FileVault) = BootContext(vault, DriverFactory(), { emptyList() })

    private fun leftovers() = root.walkTopDown().filter { it.isFile }.map { it.name }.toList()

    @Test
    fun nothingPendingReachesTheAccountCreatedAfterAnErasure() {
        val vault = FileVault(root).apply { setup("123456") }
        val boot = boot(vault)
        val old = boot.buildContainer()
        old.pendingInvite.value = "STADE2-SYNTHETIC"
        old.pendingOpenChat.value = "synthetic-contact"
        old.pendingOpenStadium.value = "synthetic-stadium"
        old.pendingOpenGroup.value = "synthetic-group"
        old.pendingGoHome.value = true
        runBlocking {
            old.close()
            boot.eraseAccount()
        }
        vault.setup("654321")
        val next = boot.buildContainer()
        try {
            assertNull(next.pendingInvite.value)
            assertNull(next.pendingOpenChat.value)
            assertNull(next.pendingOpenStadium.value)
            assertNull(next.pendingOpenGroup.value)
            assertFalse(next.pendingGoHome.value)
            assertTrue(next.pendingStickerImport.value.isEmpty())
        } finally {
            runBlocking { next.close() }
        }
    }

    @Test
    fun anErasureStoppedAfterTheKeysIsFinishedAtTheNextStart() {
        val vault = FileVault(root).apply { setup("123456") }
        val boot = boot(vault)
        runBlocking { boot.buildContainer().close() }
        assertTrue("stade.db" in leftovers())
        vault.destroyKeys()

        val restarted = FileVault(root)
        assertEquals(emptyList(), leftovers().filter { it.startsWith("stade.db") || it == "stade.vault" })
        boot(restarted)
        assertEquals(emptyList(), leftovers())
    }

    @Test
    fun anAccountCreatedAfterAnErasureIsNeverErasedAgain() {
        val vault = FileVault(root).apply { setup("123456") }
        vault.destroyKeys()
        vault.setup("654321")
        val boot = boot(vault)
        runBlocking { boot.buildContainer().close() }
        val before = leftovers()

        val restarted = FileVault(root)
        boot(restarted)
        assertTrue(restarted.isInitialized())
        assertTrue("stade.db" in before && leftovers().containsAll(before))
        assertTrue(restarted.tryAutoUnlock() || restarted.unlock("654321") == dev.stade.security.UnlockOutcome.Success)
    }

    @Test
    fun copiedTextIsRemovedOnlyWhileItIsStillOnTheClipboard() {
        var clipboard: String? = null
        val copied = CopiedText({ clipboard }, { clipboard = null })
        clipboard = "from another app"
        copied.forget()
        assertEquals("from another app", clipboard)
        clipboard = "synthetic invite"
        copied.remember("synthetic invite")
        copied.forget()
        assertNull(clipboard)
        copied.remember("synthetic message")
        clipboard = "from another app"
        copied.forget()
        assertEquals("from another app", clipboard)
    }

    @Test
    fun everyCopyInTheAppIsRemembered() {
        val direct = File(sources, "commonMain").walkTopDown()
            .filter { it.extension == "kt" && it.name != "CopiedText.kt" }
            .filter { Regex("""clipboard(Manager)?\.setText\(""").containsMatchIn(it.readText()) }
            .map { it.name }.toList()
        assertEquals(emptyList(), direct)
    }

    @Test
    fun everyErasureRemovesNotificationsShortcutsAndCopies() {
        fun text(path: String) = File(sources, path).readText()
        val traces = text("commonMain/kotlin/dev/stade/BootContext.kt") + text("commonMain/kotlin/dev/stade/AppContainer.kt")
        assertEquals(3, Regex("""forgetTraces\(\)""").findAll(traces).count { it.value.isNotEmpty() })
        val android = text("androidMain/kotlin/dev/stade/notification/NotificationPrefs.android.kt")
        assertTrue("actual fun clearConversationShortcuts()" in android)
        assertTrue("removeLongLivedShortcuts" in android.substringAfter("fun clearConversationShortcuts()").substringBefore("actual fun"))
        for (screen in listOf("StadeApp.kt", "screens/LockScreen.kt")) {
            assertFalse("vault.wipe()" in text("commonMain/kotlin/dev/stade/ui/$screen"), screen)
        }
    }
}

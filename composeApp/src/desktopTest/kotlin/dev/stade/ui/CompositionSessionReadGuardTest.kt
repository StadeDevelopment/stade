package dev.stade.ui

import java.io.File
import kotlin.test.Test
import kotlin.test.assertTrue

class CompositionSessionReadGuardTest {
    private val sessionBoundManagers = listOf(
        "db", "contacts", "groups", "stadiums", "messages", "secrets", "archivedChats", "pinnedChats",
        "starredMessages", "pinnedMessages", "chatWallpapers", "identities", "stickers", "scheduledMessages",
        "transportSettings", "handshake"
    ).joinToString("|")

    private val forbidden = listOf(
        Regex("""initial = remember(\([^)]*\))? \{ container\.($sessionBoundManagers)\."""),
        Regex("""remember(\([^)]*\))? \{ container\.($sessionBoundManagers)\.(?!observe)[a-zA-Z]+\("""),
        Regex("""remember(\([^)]*\))? \{[^}]*\(container\.db\)"""),
        Regex("""mutableStateOf\(!?container\.($sessionBoundManagers)\."""),
        Regex("""initial = [a-zA-Z]+\.map \{ container\.""")
    )

    @Test
    fun everyChatListHelperReadsThroughTheSessionGate() {
        val source = File("src/commonMain/kotlin/dev/stade/ui/ChatListReads.kt").readText()
        val helpers = source.split("\nfun AppContainer.").drop(1)
        assertTrue(helpers.size >= 14, "expected the chat list helpers, found ${helpers.size}")
        val ungated = helpers.filterNot { "sessionRead(" in it }.map { it.substringBefore("(") }
        assertTrue(ungated.isEmpty(), "chat list helpers bypass the session gate: $ungated")
    }

    @Test
    fun noComposableReadsTheDatabaseOutsideTheSessionGate() {
        val root = File("src/commonMain/kotlin/dev/stade/ui")
        assertTrue(root.isDirectory, "ui sources not found from ${File(".").absolutePath}")
        val violations = root.walkTopDown().filter { it.isFile && it.extension == "kt" }.flatMap { file ->
            file.readLines().mapIndexedNotNull { index, line ->
                if (forbidden.any { it.containsMatchIn(line) }) "${file.relativeTo(root)}:${index + 1}: ${line.trim()}" else null
            }
        }.toList()
        assertTrue(violations.isEmpty(), "composition-time database reads bypass the session gate:\n" + violations.joinToString("\n"))
    }
}

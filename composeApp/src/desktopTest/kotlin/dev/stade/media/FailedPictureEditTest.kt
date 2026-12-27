package dev.stade.media

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFails
import kotlin.test.assertFalse

class FailedPictureEditTest {
    private val unreadable = ByteArray(64) { it.toByte() }
    private val stroke = EditStroke(listOf(Offset(0.1f, 0.1f), Offset(0.9f, 0.9f)), Color.Black, 0.1f)

    @Test
    fun anEditThatCannotBeAppliedNeverReturnsTheOriginal() {
        assertFails { applyMediaEdits(unreadable, null, listOf(stroke)) }
        assertFails { applyMediaEdits(unreadable, CropRect(0.2f, 0.2f, 0.5f, 0.5f), emptyList()) }
    }

    @Test
    fun noPlatformFallsBackToTheOriginalPicture() {
        val sources = File("src").takeIf { it.isDirectory } ?: File("composeApp/src")
        val falling = sources.walkTopDown().filter { it.name.startsWith("MediaEditor") }
            .filter { "return original" in it.readText() || "getOrDefault(imageBytes)" in it.readText() }
            .map { it.name }.toList()
        assertEquals(emptyList(), falling)
        val android = File(sources, "androidMain/kotlin/dev/stade/media/MediaEditor.android.kt").readText()
        assertFalse(Regex("""(?m)^\s*edited\.compress\(""").containsMatchIn(android))
    }
}

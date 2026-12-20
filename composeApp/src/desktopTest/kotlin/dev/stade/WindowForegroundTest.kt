package dev.stade

import java.io.File
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class WindowForegroundTest {
    private val main = File("src/desktopMain/kotlin/dev/stade/Main.kt").readText()

    @Test
    fun `bringing the window forward for an invite keeps keyboard focus on the app content`() {
        assertFalse(main.contains("window.requestFocus()"), "requesting focus on the frame moves keyboard input away from the PIN field")
        assertTrue(main.contains("bringToFrontKeepingContentFocus(window)"))
    }

    @Test
    fun `the content focus target is never the frame itself`() {
        val source = File("src/desktopMain/kotlin/dev/stade/WindowForeground.kt").readText()
        assertTrue(source.contains("recent !== window"))
        assertTrue(source.contains("focusTraversalPolicy"))
    }
}

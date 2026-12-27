package dev.stade.ui

import androidx.compose.ui.platform.ClipboardManager
import androidx.compose.ui.text.AnnotatedString
import dev.stade.media.mediaCacheName
import dev.stade.message.withoutTypedTextMark

internal expect fun readClipboardText(): String?

internal expect fun emptyClipboard()

internal class CopiedText(private val current: () -> String?, private val empty: () -> Unit) {
    private var digest: String? = null

    @Synchronized
    fun remember(text: String) {
        digest = digestOf(text)
    }

    @Synchronized
    fun forget() {
        val last = digest ?: return
        digest = null
        val now = runCatching { current() }.getOrNull()
        if (now == null || digestOf(now) == last) empty()
    }

    private fun digestOf(text: String): String = mediaCacheName(text.encodeToByteArray())
}

internal val copiedText = CopiedText(::readClipboardText, ::emptyClipboard)

fun ClipboardManager.copyText(text: String) {
    val shown = withoutTypedTextMark(text)
    copiedText.remember(shown)
    setText(AnnotatedString(shown))
}

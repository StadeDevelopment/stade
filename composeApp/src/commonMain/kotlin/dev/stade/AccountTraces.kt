package dev.stade

import dev.stade.media.clearCopiedPictures
import dev.stade.media.clearMediaCaches
import dev.stade.notification.clearAllMessageNotifications
import dev.stade.notification.clearConversationShortcuts
import dev.stade.ui.copiedText

internal fun forgetTraces() {
    runCatching { clearAllMessageNotifications() }
    runCatching { clearConversationShortcuts() }
    runCatching { clearMediaCaches() }
    runCatching { clearCopiedPictures() }
    runCatching { copiedText.forget() }
}

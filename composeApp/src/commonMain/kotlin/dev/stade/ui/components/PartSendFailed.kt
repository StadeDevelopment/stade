package dev.stade.ui.components

import dev.stade.message.PartKind
import dev.stade.ui.i18n.AppStrings

internal fun AppStrings.partSendFailed(kind: PartKind): String = when (kind) {
    PartKind.TEXT -> sendFailed("")
    PartKind.IMAGE -> photoSendFailed
    PartKind.VIDEO -> videoSendFailed
    PartKind.VOICE -> voiceSendFailed
}

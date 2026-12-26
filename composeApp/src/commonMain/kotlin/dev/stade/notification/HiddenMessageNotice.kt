package dev.stade.notification

enum class HiddenMessageNotice { CANCEL, REFRESH, KEEP }

fun hiddenMessageNotice(
    unread: Long,
    shownCount: Int?,
    notificationsEnabled: Boolean,
    contentHidden: Boolean
): HiddenMessageNotice = when {
    unread <= 0L -> HiddenMessageNotice.CANCEL
    !notificationsEnabled || !contentHidden -> HiddenMessageNotice.KEEP
    shownCount != null && unread < shownCount -> HiddenMessageNotice.REFRESH
    else -> HiddenMessageNotice.KEEP
}

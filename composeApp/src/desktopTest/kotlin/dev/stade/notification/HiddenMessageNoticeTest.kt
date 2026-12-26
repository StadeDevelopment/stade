package dev.stade.notification

import kotlin.test.Test
import kotlin.test.assertEquals

class HiddenMessageNoticeTest {
    private fun notice(unread: Long, shownCount: Int?, enabled: Boolean = true, hidden: Boolean = true) =
        hiddenMessageNotice(unread, shownCount, enabled, hidden)

    @Test
    fun aGrowingCountNeverRaisesANotificationByItself() {
        assertEquals(HiddenMessageNotice.KEEP, notice(unread = 1, shownCount = null))
        assertEquals(HiddenMessageNotice.KEEP, notice(unread = 5, shownCount = 4))
    }

    @Test
    fun aShrinkingCountRefreshesOnlyAVisibleNotification() {
        assertEquals(HiddenMessageNotice.REFRESH, notice(unread = 2, shownCount = 3))
        assertEquals(HiddenMessageNotice.KEEP, notice(unread = 2, shownCount = null))
    }

    @Test
    fun readingEverythingRemovesTheNotification() {
        assertEquals(HiddenMessageNotice.CANCEL, notice(unread = 0, shownCount = 3))
        assertEquals(HiddenMessageNotice.CANCEL, notice(unread = 0, shownCount = null, enabled = false, hidden = false))
    }

    @Test
    fun disabledOrVisibleContentNotificationsAreLeftAlone() {
        assertEquals(HiddenMessageNotice.KEEP, notice(unread = 1, shownCount = 3, enabled = false))
        assertEquals(HiddenMessageNotice.KEEP, notice(unread = 1, shownCount = 3, hidden = false))
    }
}

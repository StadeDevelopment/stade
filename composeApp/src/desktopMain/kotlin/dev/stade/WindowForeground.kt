package dev.stade

import java.awt.Component
import java.awt.Window

internal fun contentFocusTarget(window: Window): Component? {
    val recent = window.mostRecentFocusOwner
    if (recent != null && recent !== window) return recent
    return window.focusTraversalPolicy?.getDefaultComponent(window)?.takeIf { it !== window }
}

internal fun bringToFrontKeepingContentFocus(window: Window) {
    val target = contentFocusTarget(window)
    window.toFront()
    target?.requestFocus()
}

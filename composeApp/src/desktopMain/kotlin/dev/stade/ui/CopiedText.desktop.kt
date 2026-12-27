package dev.stade.ui

import java.awt.Toolkit
import java.awt.datatransfer.DataFlavor
import java.awt.datatransfer.StringSelection

internal actual fun readClipboardText(): String? =
    runCatching { Toolkit.getDefaultToolkit().systemClipboard.getData(DataFlavor.stringFlavor) as? String }.getOrNull().orEmpty()

internal actual fun emptyClipboard() {
    Toolkit.getDefaultToolkit().systemClipboard.setContents(StringSelection(""), null)
}

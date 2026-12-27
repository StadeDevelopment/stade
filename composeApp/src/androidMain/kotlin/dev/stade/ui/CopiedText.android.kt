package dev.stade.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.os.Build
import dev.stade.StadeApplication

private fun clipboard(): ClipboardManager? =
    StadeApplication.instance.getSystemService(ClipboardManager::class.java)

internal actual fun readClipboardText(): String? {
    val clip = clipboard()?.primaryClip ?: return null
    return (if (clip.itemCount > 0) clip.getItemAt(0).text else null)?.toString().orEmpty()
}

internal actual fun emptyClipboard() {
    val clipboard = clipboard() ?: return
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) clipboard.clearPrimaryClip()
    else clipboard.setPrimaryClip(ClipData.newPlainText("", ""))
}

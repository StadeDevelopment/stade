package dev.stade.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import dev.stade.ui.components.isGifBytes
import dev.stade.ui.i18n.LocalStrings
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import java.awt.FileDialog
import java.awt.Frame
import java.io.File

actual class MediaPickerLauncher(private val doLaunch: () -> Unit) {
    actual fun launch() = doLaunch()
}

private val IMAGE_EXTS = setOf("jpg", "jpeg", "png", "gif", "bmp", "webp")
private val VIDEO_EXTS = setOf("mp4")

private fun openNativeMediaDialog(title: String, imagesOnly: Boolean): Array<File> {
    val dialog = FileDialog(null as Frame?, title, FileDialog.LOAD)
    dialog.isMultipleMode = true
    dialog.setFilenameFilter { _, name ->
        val ext = name.substringAfterLast('.', "").lowercase()
        if (imagesOnly) ext in IMAGE_EXTS else ext in IMAGE_EXTS || ext in VIDEO_EXTS
    }
    dialog.isVisible = true
    return dialog.files ?: emptyArray()
}

@Composable
actual fun rememberMediaPickerLauncher(
    onImages: (List<ByteArray>) -> Unit,
    onVideo: (ByteArray) -> Unit,
    imagesOnly: Boolean,
    preserveAnimatedGif: Boolean
): MediaPickerLauncher {
    val scope = rememberCoroutineScope()
    val title = LocalStrings.current.selectMediaTitle
    return remember(title, imagesOnly) {
        MediaPickerLauncher {
            scope.launch(Dispatchers.IO) {
                val files = openNativeMediaDialog(title, imagesOnly)
                if (files.isEmpty()) return@launch
                val images = mutableListOf<ByteArray>()
                var video: ByteArray? = null
                for (file in files) {
                    val ext = file.name.substringAfterLast('.', "").lowercase()
                    if (ext in VIDEO_EXTS) {
                        if (video == null) {
                            video = runCatching { file.readBytes() }.getOrNull()
                        }
                    } else {
                        runCatching {
                            val raw = file.readBytes()
                            if (preserveAnimatedGif && isGifBytes(raw)) raw else compressImageForAttach(raw)
                        }.getOrNull()?.let { images.add(it) }
                    }
                }
                if (images.isNotEmpty()) onImages(images)
                video?.let { onVideo(it) }
            }
        }
    }
}

internal fun compressImageForAttach(bytes: ByteArray): ByteArray? = jpegWithin(bytes, 1280)

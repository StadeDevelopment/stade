package dev.stade.ui

import androidx.compose.runtime.Composable
import dev.stade.media.MediaRejection

expect class MediaPickerLauncher {
    fun launch()
}

@Composable
expect fun rememberMediaPickerLauncher(
    onImages: (List<ByteArray>) -> Unit,
    onVideo: (ByteArray) -> Unit,
    imagesOnly: Boolean = false,
    preserveAnimatedGif: Boolean = false,
    onRejected: (MediaRejection) -> Unit = {}
): MediaPickerLauncher

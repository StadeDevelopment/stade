package dev.stade.ui

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext
import dev.stade.ui.components.isGifBytes

actual class MediaPickerLauncher(private val doLaunch: () -> Unit) {
    actual fun launch() = doLaunch()
}

@Composable
actual fun rememberMediaPickerLauncher(
    onImages: (List<ByteArray>) -> Unit,
    onVideo: (ByteArray) -> Unit,
    imagesOnly: Boolean,
    preserveAnimatedGif: Boolean
): MediaPickerLauncher {
    val context = LocalContext.current
    val launcher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.PickMultipleVisualMedia()
    ) { uris ->
        if (uris.isNullOrEmpty()) return@rememberLauncherForActivityResult
        val images = mutableListOf<ByteArray>()
        var video: ByteArray? = null
        for (uri in uris) {
            val mime = context.contentResolver.getType(uri).orEmpty()
            if (mime.startsWith("video/")) {
                if (video == null) {
                    runCatching {
                        context.contentResolver.openInputStream(uri)?.readBytes()
                    }.getOrNull()?.let { video = it }
                }
            } else {
                runCatching {
                    context.contentResolver.openInputStream(uri)?.readBytes()?.let { raw ->
                        if (preserveAnimatedGif && isGifBytes(raw)) raw else compressImageForAttach(raw)
                    }
                }.getOrNull()?.let { images.add(it) }
            }
        }
        if (images.isNotEmpty()) onImages(images)
        video?.let { onVideo(it) }
    }
    val mediaType = if (imagesOnly) {
        ActivityResultContracts.PickVisualMedia.ImageOnly
    } else {
        ActivityResultContracts.PickVisualMedia.ImageAndVideo
    }
    return MediaPickerLauncher {
        dev.stade.allowAppStartedExternalActivity()
        launcher.launch(PickVisualMediaRequest(mediaType))
    }
}

private fun compressImageForAttach(bytes: ByteArray): ByteArray? = jpegWithin(bytes, 1280, 80)

package dev.stade.ui

import android.content.Context
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.platform.LocalContext
import dev.stade.media.MediaRejection
import dev.stade.media.readPickedPicture
import dev.stade.media.readPickedVideo
import dev.stade.media.rebuiltVideo
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

actual class MediaPickerLauncher(private val doLaunch: () -> Unit) {
    actual fun launch() = doLaunch()
}

private class PickedMedia(val images: List<ByteArray>, val video: ByteArray?, val rejections: Set<MediaRejection>)

@Composable
actual fun rememberMediaPickerLauncher(
    onImages: (List<ByteArray>) -> Unit,
    onVideo: (ByteArray) -> Unit,
    imagesOnly: Boolean,
    preserveAnimatedGif: Boolean,
    onRejected: (MediaRejection) -> Unit
): MediaPickerLauncher {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val launcher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.PickMultipleVisualMedia()
    ) { uris ->
        if (uris.isNullOrEmpty()) return@rememberLauncherForActivityResult
        scope.launch {
            val picked = withContext(Dispatchers.IO) { readPicked(context, uris, preserveAnimatedGif) }
            if (picked.images.isNotEmpty()) onImages(picked.images)
            picked.video?.let(onVideo)
            picked.rejections.forEach(onRejected)
        }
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

private fun readPicked(context: Context, uris: List<Uri>, preserveAnimatedGif: Boolean): PickedMedia {
    val resolver = context.contentResolver
    val images = mutableListOf<ByteArray>()
    val rejections = mutableSetOf<MediaRejection>()
    var video: ByteArray? = null
    for (uri in uris) {
        if (resolver.getType(uri).orEmpty().startsWith("video/")) {
            if (video != null) continue
            val picked = runCatching {
                resolver.openInputStream(uri)?.use { input -> readPickedVideo(input) { rebuiltVideo(context, uri) } }
            }.getOrNull() ?: continue
            video = picked.bytes
            picked.rejection?.let(rejections::add)
        } else {
            val picked = runCatching {
                resolver.openInputStream(uri)?.use { it.readBytes() }
                    ?.let { readPickedPicture(it, preserveAnimatedGif, ::compressImageForAttach) }
            }.getOrNull() ?: continue
            picked.bytes?.let(images::add)
            picked.rejection?.let(rejections::add)
        }
    }
    return PickedMedia(images, video, rejections)
}

private fun compressImageForAttach(bytes: ByteArray): ByteArray? = jpegWithin(bytes, 1280, 80)

package dev.stade.media

import dev.stade.sticker.isPngBytes
import dev.stade.sticker.isWebpBytes
import dev.stade.ui.components.isGifBytes

enum class PictureFormat(val extension: String, val mimeType: String) {
    Jpeg("jpg", "image/jpeg"),
    Png("png", "image/png"),
    Gif("gif", "image/gif"),
    Webp("webp", "image/webp")
}

fun pictureFormat(bytes: ByteArray): PictureFormat = when {
    isPngBytes(bytes) -> PictureFormat.Png
    isGifBytes(bytes) -> PictureFormat.Gif
    isWebpBytes(bytes) -> PictureFormat.Webp
    else -> PictureFormat.Jpeg
}

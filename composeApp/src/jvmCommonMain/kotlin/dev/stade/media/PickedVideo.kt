package dev.stade.media

import dev.stade.message.MAX_ATTACHMENT_BYTES
import java.io.ByteArrayOutputStream
import java.io.InputStream

private const val MAX_PICKED_VIDEO_BYTES = 4 * MAX_ATTACHMENT_BYTES

class PickedVideo(val bytes: ByteArray?, val rejection: MediaRejection?)

fun readPickedVideo(input: InputStream, rebuild: () -> ByteArray? = { null }): PickedVideo {
    val raw = readAtMost(input, MAX_PICKED_VIDEO_BYTES) ?: return PickedVideo(null, MediaRejection.VideoTooLarge)
    val clean = withoutVideoMetadata(raw) ?: runCatching(rebuild).getOrNull()
    return PickedVideo(clean, if (clean == null) MediaRejection.HiddenDetailsKept else null)
}

private fun readAtMost(input: InputStream, limit: Int): ByteArray? {
    val whole = ByteArrayOutputStream()
    val buffer = ByteArray(64 * 1024)
    while (true) {
        val count = input.read(buffer)
        if (count < 0) return whole.toByteArray()
        if (whole.size() + count > limit) return null
        whole.write(buffer, 0, count)
    }
}

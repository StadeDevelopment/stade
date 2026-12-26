package dev.stade.media

import dev.stade.ui.components.isGifBytes

class PickedPicture(val bytes: ByteArray?, val rejection: MediaRejection?)

fun readPickedPicture(raw: ByteArray, keepsAnimation: Boolean, encode: (ByteArray) -> ByteArray?): PickedPicture {
    if (!keepsAnimation || !isGifBytes(raw)) return PickedPicture(encode(raw), null)
    val clean = stickerWithoutMetadata(raw)
    return PickedPicture(clean, if (clean == null) MediaRejection.HiddenDetailsKept else null)
}

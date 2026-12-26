package dev.stade.media

import dev.stade.sticker.isWebpBytes
import dev.stade.ui.components.isGifBytes

private class UnsupportedPicture : RuntimeException()

private const val GIF_EXTENSION = 0x21
private const val GIF_IMAGE = 0x2c
private const val GIF_END = 0x3b
private const val GIF_FRAME_CONTROL = 0xf9
private const val GIF_APPLICATION = 0xff
private val GIF_LOOP_NAMES = setOf("NETSCAPE2.0", "ANIMEXTS1.0")
private val WEBP_PICTURE_CHUNKS = setOf("VP8X", "ANIM", "ANMF", "ALPH", "VP8 ", "VP8L", "ICCP")
private const val WEBP_HEADER = 12
private const val WEBP_FRAME_FIELDS = 16
private const val WEBP_METADATA_FLAGS = 0x0c

fun stickerWithoutMetadata(bytes: ByteArray): ByteArray? = try {
    when {
        isGifBytes(bytes) -> cleanGif(bytes)
        isWebpBytes(bytes) -> cleanWebp(bytes)
        else -> bytes
    }
} catch (_: RuntimeException) {
    null
}

private fun ByteArray.unsigned(at: Int): Int = this[at].toInt() and 0xff

private class KeptRanges(private val source: ByteArray) {
    private val ranges = mutableListOf<IntRange>()

    fun keep(from: Int, until: Int) {
        if (until > source.size) throw UnsupportedPicture()
        ranges += from until until
    }

    fun joined(): ByteArray {
        val whole = ByteArray(ranges.sumOf { it.last + 1 - it.first })
        var position = 0
        ranges.forEach { range ->
            source.copyInto(whole, position, range.first, range.last + 1)
            position += range.last + 1 - range.first
        }
        return whole
    }
}

private fun gifColorTableSize(flags: Int): Int = if (flags and 0x80 != 0) 3 shl ((flags and 7) + 1) else 0

private fun gifBlocksEnd(bytes: ByteArray, from: Int): Int {
    var position = from
    while (bytes.unsigned(position) != 0) position += bytes.unsigned(position) + 1
    return position + 1
}

private fun cleanGif(bytes: ByteArray): ByteArray {
    val kept = KeptRanges(bytes)
    var position = 13 + gifColorTableSize(bytes.unsigned(10))
    kept.keep(0, position)
    var frameControl: IntRange? = null
    var pictures = 0
    while (position < bytes.size && bytes.unsigned(position) != GIF_END) {
        val start = position
        when (bytes.unsigned(position)) {
            GIF_EXTENSION -> {
                position = gifBlocksEnd(bytes, start + 2)
                when (bytes.unsigned(start + 1)) {
                    GIF_FRAME_CONTROL -> frameControl = start until position
                    GIF_APPLICATION -> if (isGifLoop(bytes, start, position)) kept.keep(start, position)
                }
            }
            GIF_IMAGE -> {
                position = gifBlocksEnd(bytes, start + 11 + gifColorTableSize(bytes.unsigned(start + 9)))
                frameControl?.let { kept.keep(it.first, it.last + 1) }
                frameControl = null
                kept.keep(start, position)
                pictures++
            }
            else -> throw UnsupportedPicture()
        }
    }
    if (pictures == 0) throw UnsupportedPicture()
    return kept.joined() + GIF_END.toByte()
}

private fun isGifLoop(bytes: ByteArray, start: Int, end: Int): Boolean =
    end - start == 19 && bytes.unsigned(start + 2) == 11 && bytes.unsigned(start + 14) == 3 &&
        bytes.decodeToString(start + 3, start + 14) in GIF_LOOP_NAMES

private fun webpNumber(bytes: ByteArray, at: Int): Int =
    (0 until 4).sumOf { bytes.unsigned(at + it) shl (8 * it) }

private fun webpNumber(value: Int): ByteArray = ByteArray(4) { (value ushr (8 * it)).toByte() }

private fun cleanWebp(bytes: ByteArray): ByteArray {
    val length = webpNumber(bytes, 4)
    if (length < 4 || length > bytes.size - 8) throw UnsupportedPicture()
    val chunks = cleanWebpChunks(bytes, WEBP_HEADER, 8 + length)
    if (chunks.isEmpty()) throw UnsupportedPicture()
    return bytes.copyOfRange(0, 4) + webpNumber(chunks.size + 4) + bytes.copyOfRange(8, WEBP_HEADER) + chunks
}

private fun cleanWebpChunks(bytes: ByteArray, from: Int, until: Int): ByteArray {
    val parts = mutableListOf<ByteArray>()
    var position = from
    while (position < until) {
        if (until - position < 8) throw UnsupportedPicture()
        val name = bytes.decodeToString(position, position + 4)
        val size = webpNumber(bytes, position + 4)
        if (size < 0 || size > until - position - 8) throw UnsupportedPicture()
        val content = position + 8
        val body = when (name) {
            "VP8X" -> bytes.copyOfRange(content, content + size).also {
                it[0] = (it[0].toInt() and WEBP_METADATA_FLAGS.inv()).toByte()
            }
            "ANMF" -> bytes.copyOfRange(content, content + WEBP_FRAME_FIELDS) +
                cleanWebpChunks(bytes, content + WEBP_FRAME_FIELDS, content + size)
            else -> bytes.copyOfRange(content, content + size)
        }
        if (name in WEBP_PICTURE_CHUNKS) {
            parts += bytes.copyOfRange(position, position + 4) + webpNumber(body.size) + body + ByteArray(body.size and 1)
        }
        position = minOf(content + size + (size and 1), until)
    }
    val whole = ByteArray(parts.sumOf { it.size })
    var written = 0
    parts.forEach { part ->
        part.copyInto(whole, written)
        written += part.size
    }
    return whole
}

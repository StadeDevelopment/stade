package dev.stade.media

private class VideoBox(val type: String, val bytes: ByteArray, val start: Int, val content: Int, val end: Int)

private class UnsupportedVideo : RuntimeException()

private class VideoChunk(val track: Int, val index: Int, val offset: Long, val size: Long)

private class VideoTrack(val box: VideoBox, val media: VideoBox, val table: VideoBox, val isSound: Boolean)

private val TRACK_HANDLERS = setOf("vide", "soun")
private val KEPT_SAMPLE_TABLES = setOf(
    "stsd", "stts", "ctts", "cslg", "stss", "stps", "stsc", "stsz", "sdtp", "sbgp", "sgpd", "subs"
)
private val DROPPED_ENTRY_BOXES = setOf("udta", "meta", "uuid", "free", "skip", "wide")
private val FIXED_SIZE_SOUND = setOf("mp4a", "samr", "sawb", "ac-3", "ec-3", "Opus", "fLaC", "alac")
private const val VIDEO_ENTRY_FIELDS = 78
private const val SOUND_ENTRY_FIELDS = 28

fun withoutVideoMetadata(source: ByteArray): ByteArray? = try {
    cleanVideo(source)
} catch (_: RuntimeException) {
    null
}

private fun unsupported(): Nothing = throw UnsupportedVideo()

private fun cleanVideo(source: ByteArray): ByteArray {
    val top = boxes(source, 0, source.size)
    if (top.any { it.type == "moof" }) unsupported()
    val movie = top.single { it.type == "moov" }
    val movieBoxes = children(movie)
    if (movieBoxes.any { it.type == "mvex" }) unsupported()
    val header = movieBoxes.single { it.type == "mvhd" }
    val tracks = movieBoxes.filter { it.type == "trak" }.mapNotNull(::readTrack)
    if (tracks.none { !it.isSound }) unsupported()

    val chunks = tracks.flatMapIndexed(::readChunks).sortedBy { it.offset }
    val total = chunks.sumOf { it.size }
    if (total > source.size) unsupported()
    if (chunks.any { it.offset < 0 || it.size < 0 || it.offset + it.size > source.size }) unsupported()

    val fileType = top.firstOrNull { it.type == "ftyp" }?.let { source.copyOfRange(it.start, it.end) }
        ?: box("ftyp", "qt  ".encodeToByteArray(), ByteArray(4), "qt  ".encodeToByteArray())
    val offsets = tracks.map { track -> IntArray(chunkCount(track.table)) }
    fun movieBox() = box(
        "moov",
        withoutTimes(header),
        *tracks.mapIndexed { index, track -> cleanTrack(track, offsets[index]) }.toTypedArray()
    )
    var position = fileType.size + movieBox().size + 8
    chunks.forEach { chunk ->
        offsets[chunk.track][chunk.index] = position
        position += chunk.size.toInt()
    }
    val media = chunks.map { source.copyOfRange(it.offset.toInt(), (it.offset + it.size).toInt()) }
    return joined(listOf(fileType, movieBox(), int32(total.toInt() + 8), "mdat".encodeToByteArray()) + media)
}

private fun readTrack(track: VideoBox): VideoTrack? {
    val media = child(track, "mdia")
    val handler = text(media.bytes, child(media, "hdlr").content + 8)
    if (handler !in TRACK_HANDLERS) return null
    return VideoTrack(track, media, child(child(media, "minf"), "stbl"), handler == "soun")
}

private fun chunkTable(table: VideoBox): VideoBox =
    children(table).single { it.type == "stco" || it.type == "co64" }

private fun chunkCount(table: VideoBox): Int {
    val offsets = chunkTable(table)
    return countOf(offsets, 4, if (offsets.type == "co64") 8 else 4)
}

private fun countOf(box: VideoBox, at: Int, entrySize: Int): Int {
    val count = number(box.bytes, box.content + at)
    if (count > (box.end - box.content - at - 4) / entrySize) unsupported()
    return count.toInt()
}

private fun readChunks(trackIndex: Int, track: VideoTrack): List<VideoChunk> {
    val bytes = track.box.bytes
    val offsets = chunkTable(track.table)
    val wide = offsets.type == "co64"
    val count = chunkCount(track.table)
    val sizes = child(track.table, "stsz")
    val uniform = number(bytes, sizes.content + 4)
    val sampleCount = number(bytes, sizes.content + 8)
    if (uniform == 0L) countOf(sizes, 8, 4)
    if (track.isSound && uniform != 0L && !hasPlainSampleSizes(track.table)) unsupported()
    val runs = child(track.table, "stsc")
    val runCount = countOf(runs, 4, 12)
    var sample = 0L
    var run = -1
    val chunks = (0 until count).map { index ->
        while (run + 1 < runCount && number(bytes, runs.content + 8 + (run + 1) * 12) <= index + 1L) run++
        if (run < 0) unsupported()
        val samples = number(bytes, runs.content + 8 + run * 12 + 4)
        if (samples > sampleCount - sample) unsupported()
        val size = if (uniform != 0L) uniform * samples else {
            (0 until samples.toInt()).sumOf { number(bytes, sizes.content + 12 + (sample.toInt() + it) * 4) }
        }
        sample += samples
        val offset = if (wide) {
            (number(bytes, offsets.content + 8 + index * 8) shl 32) or number(bytes, offsets.content + 12 + index * 8)
        } else number(bytes, offsets.content + 8 + index * 4)
        VideoChunk(trackIndex, index, offset, size)
    }
    if (sample != sampleCount) unsupported()
    return chunks
}

private fun sampleEntries(table: VideoBox): List<VideoBox> {
    val description = child(table, "stsd")
    val entries = boxes(description.bytes, description.content + 8, description.end)
    if (entries.isEmpty() || entries.size.toLong() != number(description.bytes, description.content + 4)) unsupported()
    return entries
}

private fun hasPlainSampleSizes(table: VideoBox): Boolean =
    sampleEntries(table).all { it.type in FIXED_SIZE_SOUND && soundVersion(it) == 0 }

private fun soundVersion(entry: VideoBox): Int = (number(entry.bytes, entry.content + 8) shr 16).toInt()

private fun cleanTrack(track: VideoTrack, offsets: IntArray): ByteArray {
    val parts = children(track.box).mapNotNull { part ->
        when (part.type) {
            "tkhd" -> withoutTimes(part)
            "edts" -> copyOf(part)
            "mdia" -> cleanMedia(track, offsets)
            else -> null
        }
    }
    return box("trak", *parts.toTypedArray())
}

private fun cleanMedia(track: VideoTrack, offsets: IntArray): ByteArray {
    val handler = child(track.media, "hdlr")
    val cleanHandler = box(
        "hdlr", ByteArray(4), handler.bytes.copyOfRange(handler.content + 4, handler.content + 12), ByteArray(13)
    )
    val information = children(child(track.media, "minf")).mapNotNull { part ->
        when (part.type) {
            "vmhd", "smhd" -> copyOf(part)
            "dinf" -> ownDataReference(part)
            "stbl" -> cleanSampleTable(track, offsets)
            else -> null
        }
    }
    return box("mdia", withoutTimes(child(track.media, "mdhd")), cleanHandler, box("minf", *information.toTypedArray()))
}

private fun ownDataReference(information: VideoBox): ByteArray {
    val references = child(information, "dref")
    val entries = boxes(references.bytes, references.content + 8, references.end)
    if (entries.isEmpty() || entries.any { number(it.bytes, it.content) and 1L == 0L }) unsupported()
    val own = box("url ", byteArrayOf(0, 0, 0, 1))
    return box("dinf", box("dref", ByteArray(4), int32(entries.size), joined(entries.map { own })))
}

private fun cleanSampleTable(track: VideoTrack, offsets: IntArray): ByteArray {
    val parts = children(track.table).filter { it.type in KEPT_SAMPLE_TABLES }.map { part ->
        if (part.type != "stsd") copyOf(part) else {
            val entries = sampleEntries(track.table).map { if (track.isSound) cleanSoundEntry(it) else cleanVideoEntry(it) }
            box("stsd", part.bytes.copyOfRange(part.content, part.content + 8), joined(entries))
        }
    }
    val table = box("stco", ByteArray(4), int32(offsets.size), joined(offsets.map(::int32)))
    return box("stbl", *parts.toTypedArray(), table)
}

private fun cleanVideoEntry(entry: VideoBox): ByteArray {
    val fields = entry.bytes.copyOfRange(entry.content, entry.content + VIDEO_ENTRY_FIELDS)
    fields.fill(0, 8, 24)
    fields.fill(0, 42, 74)
    return box(entry.type, fields, keptEntryBoxes(entry, VIDEO_ENTRY_FIELDS))
}

private fun cleanSoundEntry(entry: VideoBox): ByteArray {
    val size = when (soundVersion(entry)) {
        0 -> SOUND_ENTRY_FIELDS
        1 -> SOUND_ENTRY_FIELDS + 16
        2 -> SOUND_ENTRY_FIELDS + 36
        else -> unsupported()
    }
    val fields = entry.bytes.copyOfRange(entry.content, entry.content + size)
    fields.fill(0, 10, 16)
    return box(entry.type, fields, keptEntryBoxes(entry, size))
}

private fun keptEntryBoxes(entry: VideoBox, from: Int): ByteArray =
    joined(boxes(entry.bytes, entry.content + from, entry.end).filter { it.type !in DROPPED_ENTRY_BOXES }.map(::copyOf))

private fun withoutTimes(header: VideoBox): ByteArray {
    val clean = copyOf(header)
    val content = header.content - header.start
    val length = when (header.bytes[header.content].toInt()) {
        0 -> 8
        1 -> 16
        else -> unsupported()
    }
    clean.fill(0, content + 4, content + 4 + length)
    return clean
}

private fun child(parent: VideoBox, type: String): VideoBox = children(parent).single { it.type == type }

private fun children(parent: VideoBox): List<VideoBox> = boxes(parent.bytes, parent.content, parent.end)

private fun boxes(bytes: ByteArray, from: Int, to: Int): List<VideoBox> {
    val found = mutableListOf<VideoBox>()
    var position = from
    while (position < to) {
        if (to - position < 8) {
            if ((position until to).any { bytes[it].toInt() != 0 }) unsupported()
            break
        }
        val short = number(bytes, position)
        val type = text(bytes, position + 4)
        val header = if (short == 1L) 16 else 8
        val size = when (short) {
            0L -> if (type == "\u0000\u0000\u0000\u0000") break else (to - position).toLong()
            1L -> {
                if (to - position < 16 || number(bytes, position + 8) != 0L) unsupported()
                number(bytes, position + 12)
            }
            else -> short
        }
        if (size < header || size > to - position) unsupported()
        val end = position + size.toInt()
        found += VideoBox(type, bytes, position, position + header, end)
        position = end
    }
    return found
}

private fun copyOf(box: VideoBox): ByteArray = box.bytes.copyOfRange(box.start, box.end)

private fun number(bytes: ByteArray, at: Int): Long =
    (0 until 4).fold(0L) { value, index -> (value shl 8) or (bytes[at + index].toLong() and 0xff) }

private fun text(bytes: ByteArray, at: Int): String =
    (0 until 4).map { (bytes[at + it].toInt() and 0xff).toChar() }.joinToString("")

private fun int32(value: Int): ByteArray = ByteArray(4) { (value ushr (24 - it * 8)).toByte() }

private fun box(type: String, vararg parts: ByteArray): ByteArray {
    val name = ByteArray(4) { type[it].code.toByte() }
    return joined(listOf(int32(8 + parts.sumOf { it.size }), name) + parts)
}

private fun joined(parts: List<ByteArray>): ByteArray {
    val whole = ByteArray(parts.sumOf { it.size })
    var position = 0
    parts.forEach { part ->
        part.copyInto(whole, position)
        position += part.size
    }
    return whole
}

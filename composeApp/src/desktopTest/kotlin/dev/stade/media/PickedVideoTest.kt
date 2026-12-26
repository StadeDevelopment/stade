package dev.stade.media

import dev.stade.message.MAX_ATTACHMENT_BYTES
import java.io.InputStream
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class PickedVideoTest {
    private val private = listOf(
        "+12.3456", "065.4321", "synthetic secret", "SyntheticCam", "SoundHandler", "Lavf", "libx264", "udta", "tmcd"
    )

    private fun fixture(name: String): ByteArray =
        assertNotNull(javaClass.getResourceAsStream("/media/$name")).use { it.readBytes() }

    private fun ByteArray.latin(): String = toString(Charsets.ISO_8859_1)

    private fun ByteArray.replaced(old: String, new: String, last: Boolean = false): ByteArray {
        val at = if (last) latin().lastIndexOf(old) else latin().indexOf(old)
        assertTrue(at >= 0, "$old is missing from the fixture")
        return copyOf().also { new.toByteArray(Charsets.ISO_8859_1).copyInto(it, at) }
    }

    private class Node(val type: String, val start: Int, val end: Int)

    private fun nodes(bytes: ByteArray, from: Int, to: Int): List<Node> {
        val found = mutableListOf<Node>()
        var at = from
        while (at + 8 <= to) {
            val size = int(bytes, at)
            if (size < 8) break
            found += Node(bytes.copyOfRange(at + 4, at + 8).latin(), at + 8, at + size)
            at += size
        }
        return found
    }

    private fun int(bytes: ByteArray, at: Int): Int = java.nio.ByteBuffer.wrap(bytes).getInt(at)

    private fun Node.inside(bytes: ByteArray, vararg path: String): Node =
        path.fold(this) { node, type -> nodes(bytes, node.start, node.end).first { it.type == type } }

    private fun tracks(bytes: ByteArray): Map<String, Node> {
        val movie = nodes(bytes, 0, bytes.size).single { it.type == "moov" }
        return nodes(bytes, movie.start, movie.end).filter { it.type == "trak" }.associateBy { track ->
            val handler = track.inside(bytes, "mdia", "hdlr")
            bytes.copyOfRange(handler.start + 8, handler.start + 12).latin()
        }
    }

    private fun samples(bytes: ByteArray, handler: String): List<List<Byte>> {
        val table = tracks(bytes).getValue(handler).inside(bytes, "mdia", "minf", "stbl")
        val sizes = table.inside(bytes, "stsz").start
        val chunks = table.inside(bytes, "stco").start
        val runs = table.inside(bytes, "stsc").start
        val found = mutableListOf<List<Byte>>()
        for (chunk in 0 until int(bytes, chunks + 4)) {
            val run = (0 until int(bytes, runs + 4)).last { int(bytes, runs + 8 + it * 12) <= chunk + 1 }
            var at = int(bytes, chunks + 8 + chunk * 4)
            repeat(int(bytes, runs + 12 + run * 12)) {
                val size = int(bytes, sizes + 12 + found.size * 4)
                found += bytes.copyOfRange(at, at + size).toList()
                at += size
            }
        }
        assertEquals(int(bytes, sizes + 8), found.size)
        return found
    }

    @Test
    fun aPickedVideoLosesItsPlaceAndDeviceButKeepsEverySample() {
        for (name in listOf("camera.mp4", "camera.mov")) {
            val raw = fixture(name)
            assertTrue(raw.latin().contains("+12.3456"), "the fixture must carry a synthetic place")
            val sent = assertNotNull(readPickedVideo(raw.inputStream()).bytes, name)
            private.forEach { assertFalse(sent.latin().contains(it), "$name still carries $it") }
            for (handler in listOf("vide", "soun")) assertEquals(samples(raw, handler), samples(sent, handler), "$name $handler")
            assertEquals(setOf("vide", "soun"), tracks(sent).keys)
        }
    }

    @Test
    fun theTimeOfRecordingIsRemoved() {
        val sent = assertNotNull(readPickedVideo(fixture("camera.mp4").inputStream()).bytes)
        val movie = nodes(sent, 0, sent.size).single { it.type == "moov" }
        val headers = listOf(movie.inside(sent, "mvhd")) +
            tracks(sent).values.flatMap { listOf(it.inside(sent, "tkhd"), it.inside(sent, "mdia", "mdhd")) }
        headers.forEach { assertContentEquals(ByteArray(8), sent.copyOfRange(it.start + 4, it.start + 12), it.type) }
    }

    @Test
    fun theContentOfATimedMetadataTrackIsRemovedWithTheTrack() {
        val sound = samples(fixture("camera.mp4"), "soun")
        val raw = fixture("camera.mp4").replaced("soun", "meta", last = true)
        val sent = assertNotNull(readPickedVideo(raw.inputStream()).bytes)
        assertEquals(setOf("vide"), tracks(sent).keys)
        val payload = sound.maxBy { it.size }.toByteArray().latin()
        assertTrue(raw.latin().contains(payload))
        assertFalse(sent.latin().contains(payload), "telemetry samples must not stay in the media data")
    }

    @Test
    fun aVideoWhoseMetadataCannotBeRemovedIsRefused() {
        val fragmented = fixture("camera.mp4") + byteArrayOf(0, 0, 0, 8) + "moof".encodeToByteArray()
        val unreadable = listOf(
            fragmented, "not a video +12.3456".encodeToByteArray(), ByteArray(0),
            byteArrayOf(0x1a, 0x45, 0xdf.toByte(), 0xa3.toByte()) + ByteArray(64),
            fixture("camera.mp4").replaced("vide", "text", last = true)
        )
        unreadable.forEach { raw ->
            val picked = readPickedVideo(raw.inputStream())
            assertNull(picked.bytes)
            assertEquals(MediaRejection.HiddenDetailsKept, picked.rejection)
        }
    }

    @Test
    fun aRebuiltVideoReplacesOneThatCannotBeCleaned() {
        val rebuilt = byteArrayOf(1, 2, 3)
        assertContentEquals(rebuilt, readPickedVideo("junk".byteInputStream()) { rebuilt }.bytes)
        assertEquals(
            MediaRejection.HiddenDetailsKept,
            readPickedVideo("junk".byteInputStream()) { error("synthetic failure") }.rejection
        )
    }

    @Test
    fun aHugeVideoIsRefusedWithoutReadingItAll() {
        var served = 0L
        val endless = object : InputStream() {
            override fun read(): Int = 0
            override fun read(b: ByteArray, off: Int, len: Int): Int = len.also { served += it }
        }
        assertEquals(MediaRejection.VideoTooLarge, readPickedVideo(endless).rejection)
        assertTrue(served < 8L * MAX_ATTACHMENT_BYTES, "read $served bytes")
    }

    @Test
    fun damagedVideosNeverThrow() {
        val random = Random(271)
        val raw = fixture("camera.mov")
        val header = raw.latin().indexOf("moov")
        repeat(4_000) {
            val broken = raw.copyOf(if (it % 4 == 0) random.nextInt(raw.size) else raw.size)
            repeat(random.nextInt(1, 6)) {
                val at = if (random.nextBoolean() && header < broken.size) random.nextInt(header, broken.size) else random.nextInt(broken.size.coerceAtLeast(1))
                if (at < broken.size) broken[at] = random.nextInt().toByte()
            }
            val clean = withoutVideoMetadata(broken)
            if (clean != null) assertTrue(clean.size <= raw.size + 64)
        }
    }
}

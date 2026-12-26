package dev.stade.media

import dev.stade.sticker.normalizeStickerBytes
import org.jetbrains.skia.Bitmap
import org.jetbrains.skia.Codec
import org.jetbrains.skia.Data
import org.jetbrains.skia.EncodedImageFormat
import org.jetbrains.skia.Image
import java.awt.Color
import java.awt.image.BufferedImage
import java.io.ByteArrayOutputStream
import javax.imageio.IIOImage
import javax.imageio.ImageIO
import javax.imageio.ImageTypeSpecifier
import javax.imageio.ImageWriteParam
import javax.imageio.metadata.IIOMetadataNode
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class StickerMetadataTest {
    private val place = "GPS 12.3456 65.4321"

    private fun ByteArray.holds(text: String): Boolean = toString(Charsets.ISO_8859_1).contains(text)

    private fun picture(color: Color, side: Int = 24): BufferedImage {
        val image = BufferedImage(side, side, BufferedImage.TYPE_INT_RGB)
        val graphics = image.createGraphics()
        graphics.color = color
        graphics.fillRect(0, 0, side, side)
        graphics.dispose()
        return image
    }

    private fun gif(): ByteArray {
        val writer = ImageIO.getImageWritersByFormatName("gif").next()
        val out = ByteArrayOutputStream()
        ImageIO.createImageOutputStream(out).use { stream ->
            writer.output = stream
            writer.prepareWriteSequence(null)
            listOf(Color.RED, Color.GREEN, Color.BLUE).forEachIndexed { index, color ->
                val image = picture(color)
                val metadata = writer.getDefaultImageMetadata(ImageTypeSpecifier(image), writer.defaultWriteParam)
                val name = metadata.nativeMetadataFormatName
                val root = metadata.getAsTree(name) as IIOMetadataNode
                val control = (0 until root.length).map { root.item(it) as IIOMetadataNode }
                    .first { it.nodeName == "GraphicControlExtension" }
                control.setAttribute("delayTime", "7")
                if (index == 0) {
                    val applications = IIOMetadataNode("ApplicationExtensions")
                    applications.appendChild(IIOMetadataNode("ApplicationExtension").apply {
                        setAttribute("applicationID", "NETSCAPE")
                        setAttribute("authenticationCode", "2.0")
                        userObject = byteArrayOf(1, 0, 0)
                    })
                    root.appendChild(applications)
                }
                metadata.setFromTree(name, root)
                writer.writeToSequence(IIOImage(image, null, metadata), null as ImageWriteParam?)
            }
            writer.endWriteSequence()
        }
        writer.dispose()
        return out.toByteArray()
    }

    private fun withGifNotes(gif: ByteArray): ByteArray {
        val start = gif.toString(Charsets.ISO_8859_1).indexOf("\u0021\u00ff\u000bNETSCAPE")
        assertTrue(start > 0)
        val comment = byteArrayOf(0x21, 0xfe.toByte(), place.length.toByte()) + place.encodeToByteArray() + 0
        val extended = byteArrayOf(0x21, 0xff.toByte(), 11) + "XMP DataXMP".encodeToByteArray() +
            byteArrayOf(place.length.toByte()) + place.encodeToByteArray() + 0
        return gif.copyOfRange(0, start) + comment + extended + gif.copyOfRange(start, gif.size) + place.encodeToByteArray()
    }

    private fun frames(bytes: ByteArray): List<Pair<Int, List<Byte>>> = Data.makeFromBytes(bytes).use { data ->
        Codec.makeFromData(data).use { codec ->
            (0 until codec.frameCount).map { index ->
                Bitmap().use { bitmap ->
                    bitmap.allocPixels(codec.imageInfo)
                    codec.readPixels(bitmap, index)
                    codec.getFrameInfo(index).duration to assertNotNull(bitmap.readPixels()).toList()
                }
            }
        }
    }

    private fun number(value: Int, length: Int = 4) = ByteArray(length) { (value ushr (8 * it)).toByte() }

    private fun chunk(name: String, body: ByteArray) =
        name.encodeToByteArray() + number(body.size) + body + ByteArray(body.size and 1)

    private fun pictureChunk(still: ByteArray): ByteArray {
        var at = 12
        while (!still.decodeToString(at, at + 4).startsWith("VP8") || still[at + 3] == 'X'.code.toByte()) {
            val size = java.nio.ByteBuffer.wrap(still).order(java.nio.ByteOrder.LITTLE_ENDIAN).getInt(at + 4)
            at += 8 + size + (size and 1)
        }
        val size = java.nio.ByteBuffer.wrap(still).order(java.nio.ByteOrder.LITTLE_ENDIAN).getInt(at + 4)
        return still.copyOfRange(at, at + 8 + size + (size and 1))
    }

    private fun animatedWebp(): ByteArray {
        val shown = listOf(Color.RED, Color.GREEN).map { color ->
            val png = ByteArrayOutputStream().also { ImageIO.write(picture(color), "png", it) }.toByteArray()
            val still = assertNotNull(Image.makeFromEncoded(png).encodeToData(EncodedImageFormat.WEBP, 80)).bytes
            chunk("ANMF", number(0, 3) + number(0, 3) + number(23, 3) + number(23, 3) + number(70, 3) + 0 + pictureChunk(still))
        }
        val body = "WEBP".encodeToByteArray() +
            chunk("VP8X", byteArrayOf(0x0e, 0, 0, 0) + number(23, 3) + number(23, 3)) +
            chunk("ANIM", ByteArray(6)) + shown[0] + shown[1] +
            chunk("EXIF", place.encodeToByteArray()) + chunk("XMP ", place.encodeToByteArray()) + chunk("CAM1", place.encodeToByteArray())
        return "RIFF".encodeToByteArray() + number(body.size) + body
    }

    @Test
    fun anAnimatedGifKeepsItsFramesAndLosesItsNotes() {
        val original = gif()
        val noted = withGifNotes(original)
        assertTrue(noted.holds(place))
        val clean = assertNotNull(normalizeStickerBytes(noted))
        assertFalse(clean.holds(place), "a comment, XMP or trailing data still travels with the GIF")
        assertTrue(clean.holds("NETSCAPE2.0"), "the GIF must keep looping")
        assertEquals(3, frames(clean).size)
        assertEquals(frames(original), frames(clean))
    }

    @Test
    fun anAnimatedWebpKeepsItsFramesAndLosesItsNotes() {
        val noted = animatedWebp()
        assertEquals(2, frames(noted).size)
        val clean = assertNotNull(normalizeStickerBytes(noted))
        assertFalse(clean.holds(place), "EXIF or XMP still travels with the WebP")
        assertEquals(2, frames(clean).size)
        assertEquals(frames(noted), frames(clean))
    }

    @Test
    fun aCleanAnimationStaysTheSame() {
        val once = assertNotNull(stickerWithoutMetadata(gif()))
        assertContentEquals(once, stickerWithoutMetadata(once))
        val webp = assertNotNull(stickerWithoutMetadata(animatedWebp()))
        assertContentEquals(webp, stickerWithoutMetadata(webp))
    }

    @Test
    fun anAnimationThatCannotBeCleanedIsRefused() {
        val broken = listOf(
            "GIF89a".encodeToByteArray() + ByteArray(32),
            withGifNotes(gif()).copyOf(60),
            animatedWebp().copyOf(80)
        )
        broken.forEach {
            assertNull(stickerWithoutMetadata(it))
            assertNull(normalizeStickerBytes(it))
        }
    }

    @Test
    fun aStillThatCannotBeReadIsNotKeptAsItIs() {
        val unreadable = byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 13, 10, 26, 10) + place.encodeToByteArray()
        assertNull(normalizeStickerBytes(unreadable))
    }

    @Test
    fun damagedAnimationsNeverThrow() {
        val random = Random(27)
        for (source in listOf(withGifNotes(gif()), animatedWebp())) repeat(3_000) {
            val broken = source.copyOf(random.nextInt(1, source.size + 1))
            repeat(3) { broken[random.nextInt(broken.size)] = random.nextInt().toByte() }
            stickerWithoutMetadata(broken)
        }
    }
}

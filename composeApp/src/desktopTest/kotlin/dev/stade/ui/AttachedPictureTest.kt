package dev.stade.ui

import java.awt.Color
import java.awt.image.BufferedImage
import java.io.ByteArrayOutputStream
import javax.imageio.ImageIO
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.jetbrains.skia.EncodedImageFormat
import org.jetbrains.skia.Image

class AttachedPictureTest {

    private fun picture(width: Int, height: Int, type: Int = BufferedImage.TYPE_INT_RGB): BufferedImage {
        val image = BufferedImage(width, height, type)
        val graphics = image.createGraphics()
        graphics.color = Color.RED
        graphics.fillRect(0, 0, width / 2, height)
        graphics.color = Color.BLUE
        graphics.fillRect(width / 2, 0, width - width / 2, height)
        graphics.dispose()
        return image
    }

    private fun BufferedImage.encoded(format: String): ByteArray =
        ByteArrayOutputStream().also { assertTrue(ImageIO.write(this, format, it)) }.toByteArray()

    private fun marked(jpeg: ByteArray, orientation: Int): ByteArray {
        val model = "Synthetic Camera\u0000".encodeToByteArray()
        val tiff = byteArrayOf(0x4d, 0x4d, 0, 42, 0, 0, 0, 8, 0, 2) +
            byteArrayOf(0x01, 0x10, 0, 2, 0, 0, 0, model.size.toByte(), 0, 0, 0, 38) +
            byteArrayOf(0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, orientation.toByte(), 0, 0) +
            byteArrayOf(0, 0, 0, 0) + model
        val body = "Exif\u0000\u0000".encodeToByteArray() + tiff
        val length = body.size + 2
        return jpeg.copyOfRange(0, 2) +
            byteArrayOf(0xff.toByte(), 0xe1.toByte(), (length shr 8).toByte(), length.toByte()) + body +
            jpeg.copyOfRange(2, jpeg.size)
    }

    private fun ByteArray.contains(text: String): Boolean =
        toString(Charsets.ISO_8859_1).contains(text)

    private fun read(bytes: ByteArray?): BufferedImage = assertNotNull(ImageIO.read(assertNotNull(bytes).inputStream()))

    private fun assertNear(expected: Color, actual: Int) {
        val color = Color(actual)
        val near = listOf(expected.red - color.red, expected.green - color.green, expected.blue - color.blue).all { it in -40..40 }
        assertTrue(near, "expected $expected but was $color")
    }

    @Test
    fun aTransparentPictureIsNotSentEmpty() {
        val transparent = picture(40, 20, BufferedImage.TYPE_INT_ARGB)
        for (x in 0 until 10) for (y in 0 until 20) transparent.setRGB(x, y, 0)
        val sent = read(compressImageForAttach(transparent.encoded("png")))
        assertEquals(40 to 20, sent.width to sent.height)
        assertNear(Color.WHITE, sent.getRGB(3, 10))
        assertNear(Color.BLUE, sent.getRGB(35, 10))
    }

    @Test
    fun aTransparentProfilePictureIsNotEmpty() {
        val sent = read(compressAvatar(picture(40, 40, BufferedImage.TYPE_INT_ARGB).encoded("png")))
        assertEquals(40, sent.width)
    }

    @Test
    fun aWebPictureIsEncodedAgainInsteadOfBeingSentAsItIs() {
        val webp = assertNotNull(
            Image.makeFromEncoded(picture(1600, 800).encoded("png")).encodeToData(EncodedImageFormat.WEBP, 90)
        ).bytes
        val sent = read(compressImageForAttach(webp))
        assertEquals(1280 to 640, sent.width to sent.height)
        assertNear(Color.RED, sent.getRGB(100, 300))
    }

    @Test
    fun aSidewaysPhotoIsTurnedAndLosesItsCameraDetails() {
        val photo = marked(picture(400, 200).encoded("jpeg"), orientation = 6)
        assertTrue(photo.contains("Synthetic Camera"))
        val bytes = assertNotNull(compressImageForAttach(photo))
        assertFalse(bytes.contains("Synthetic Camera"))
        val sent = read(bytes)
        assertEquals(200 to 400, sent.width to sent.height)
        assertNear(Color.RED, sent.getRGB(100, 50))
        assertNear(Color.BLUE, sent.getRGB(100, 350))
    }

    @Test
    fun aFileThatIsNotAPictureIsNotSent() {
        assertNull(compressImageForAttach("synthetic text".encodeToByteArray()))
        assertNull(compressImageForAttach(ByteArray(0)))
    }
}

package dev.stade.ui

import androidx.compose.ui.graphics.toAwtImage
import androidx.compose.ui.graphics.toComposeImageBitmap
import java.awt.Color
import java.awt.Image
import java.awt.image.BufferedImage
import java.io.ByteArrayOutputStream
import javax.imageio.ImageIO
import org.jetbrains.skia.Image as SkiaImage

private fun readPicture(bytes: ByteArray): BufferedImage? =
    runCatching { SkiaImage.makeFromEncoded(bytes).use { it.toComposeImageBitmap().toAwtImage() } }.getOrNull()
        ?: runCatching { ImageIO.read(bytes.inputStream()) }.getOrNull()

internal fun jpegWithin(bytes: ByteArray, maxDim: Int): ByteArray? {
    val source = readPicture(bytes) ?: return null
    val scale = minOf(1f, maxDim.toFloat() / maxOf(source.width, source.height))
    val width = (source.width * scale).toInt().coerceAtLeast(1)
    val height = (source.height * scale).toInt().coerceAtLeast(1)
    val opaque = BufferedImage(width, height, BufferedImage.TYPE_INT_RGB)
    val graphics = opaque.createGraphics()
    try {
        graphics.color = Color.WHITE
        graphics.fillRect(0, 0, width, height)
        val drawn = if (scale < 1f) source.getScaledInstance(width, height, Image.SCALE_SMOOTH) else source
        graphics.drawImage(drawn, 0, 0, null)
    } finally {
        graphics.dispose()
    }
    val out = ByteArrayOutputStream()
    return if (ImageIO.write(opaque, "jpeg", out)) out.toByteArray() else null
}

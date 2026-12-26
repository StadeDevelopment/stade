package dev.stade.ui

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.media.ExifInterface
import java.io.ByteArrayOutputStream

private fun uprightTurn(bytes: ByteArray): Matrix? {
    val orientation = runCatching {
        ExifInterface(bytes.inputStream())
            .getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
    }.getOrDefault(ExifInterface.ORIENTATION_NORMAL)
    val (degrees, mirrored) = when (orientation) {
        ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> 0f to true
        ExifInterface.ORIENTATION_ROTATE_180 -> 180f to false
        ExifInterface.ORIENTATION_FLIP_VERTICAL -> 180f to true
        ExifInterface.ORIENTATION_TRANSPOSE -> 270f to true
        ExifInterface.ORIENTATION_ROTATE_90 -> 90f to false
        ExifInterface.ORIENTATION_TRANSVERSE -> 90f to true
        ExifInterface.ORIENTATION_ROTATE_270 -> 270f to false
        else -> return null
    }
    return Matrix().apply {
        if (mirrored) postScale(-1f, 1f)
        postRotate(degrees)
    }
}

internal fun jpegWithin(bytes: ByteArray, maxDim: Int, quality: Int): ByteArray? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
    val options = BitmapFactory.Options()
    options.inSampleSize = 1
    while (maxOf(bounds.outWidth, bounds.outHeight) / (options.inSampleSize * 2) >= maxDim) options.inSampleSize *= 2
    val source = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options) ?: return null
    val scale = minOf(1f, maxDim.toFloat() / maxOf(source.width, source.height))
    val scaled = if (scale < 1f) {
        Bitmap.createScaledBitmap(
            source,
            (source.width * scale).toInt().coerceAtLeast(1),
            (source.height * scale).toInt().coerceAtLeast(1),
            true
        )
    } else source
    val upright = uprightTurn(bytes)?.let {
        Bitmap.createBitmap(scaled, 0, 0, scaled.width, scaled.height, it, true)
    } ?: scaled
    val opaque = Bitmap.createBitmap(upright.width, upright.height, Bitmap.Config.ARGB_8888)
    Canvas(opaque).apply {
        drawColor(Color.WHITE)
        drawBitmap(upright, 0f, 0f, null)
    }
    val out = ByteArrayOutputStream()
    return if (opaque.compress(Bitmap.CompressFormat.JPEG, quality, out)) out.toByteArray() else null
}

package dev.stade.media

import java.io.File
import kotlin.io.path.createTempDirectory
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class SavedPictureTest {
    private val cache = createTempDirectory("stade-copied").toFile()
    private val png = byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 13, 10, 26, 10)

    @AfterTest
    fun clean() {
        cache.deleteRecursively()
    }

    private fun androidSaver() = File("src/androidMain/kotlin/dev/stade/ui/MediaSaver.android.kt").readText()

    @Test
    fun aPictureIsNamedAfterItsRealFormat() {
        val webp = "RIFF".encodeToByteArray() + ByteArray(4) + "WEBP".encodeToByteArray()
        assertEquals("png" to "image/png", pictureFormat(png).let { it.extension to it.mimeType })
        assertEquals("gif" to "image/gif", pictureFormat("GIF89a".encodeToByteArray()).let { it.extension to it.mimeType })
        assertEquals("webp" to "image/webp", pictureFormat(webp).let { it.extension to it.mimeType })
        assertEquals("jpg" to "image/jpeg", pictureFormat(byteArrayOf(-1, -40, -1)).let { it.extension to it.mimeType })
        assertEquals("png", storeCopiedPicture(cache, png).extension)
    }

    @Test
    fun savingOnAndroidAndDesktopUsesTheRealFormat() {
        val desktop = File("src/desktopMain/kotlin/dev/stade/ui/MediaSaver.desktop.kt").readText()
        for (source in listOf(androidSaver(), desktop)) {
            assertTrue("pictureFormat(bytes)" in source.substringAfter("saveImageToGallery").substringBefore("actual suspend fun"))
            assertFalse("\".jpg\"" in source || "\"jpg\"" in source)
        }
    }

    @Test
    fun copyingAPictureOnAndroidStaysOutOfTheGallery() {
        val copy = androidSaver().substringAfter("actual suspend fun copyImageToClipboard").substringBefore("actual suspend fun")
        assertFalse("MediaStore" in copy, "a copied picture must not be written to the public gallery")
        assertTrue("storeCopiedPicture(" in copy && "FileProvider" in copy)
        val paths = File("src/androidMain/res/xml/file_paths.xml").readText()
        assertTrue("path=\"$COPIED_PICTURE_DIR/\"" in paths)
    }

    @Test
    fun onlyTheLastCopiedPictureIsKeptAndItExpires() {
        storeCopiedPicture(cache, byteArrayOf(1), now = 1_000)
        val second = storeCopiedPicture(cache, png, now = 2_000)
        assertEquals(listOf(second), File(cache, COPIED_PICTURE_DIR).listFiles()?.toList())
        assertContentEquals(png, second.readBytes())
        removeCopiedPictures(cache, unlessNewerThan = second.lastModified() - 1)
        assertTrue(second.exists())
        removeCopiedPictures(cache, unlessNewerThan = second.lastModified() + 1)
        assertFalse(second.exists())
        storeCopiedPicture(cache, png)
        removeCopiedPictures(cache)
        assertEquals(0, File(cache, COPIED_PICTURE_DIR).listFiles()?.size)
    }
}

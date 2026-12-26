package dev.stade.media

import java.io.File

const val COPIED_PICTURE_DIR = "clipboard"
const val COPIED_PICTURE_LIFETIME_MS = 10L * 60 * 1000

fun storeCopiedPicture(cacheRoot: File, bytes: ByteArray, now: Long = System.currentTimeMillis()): File {
    val folder = File(cacheRoot, COPIED_PICTURE_DIR)
    folder.mkdirs()
    removeCopiedPictures(cacheRoot)
    return File(folder, "stade_" + now + "." + pictureFormat(bytes).extension).apply { writeBytes(bytes) }
}

fun removeCopiedPictures(cacheRoot: File, unlessNewerThan: Long = Long.MAX_VALUE) {
    File(cacheRoot, COPIED_PICTURE_DIR).listFiles()?.forEach { file ->
        if (file.lastModified() < unlessNewerThan) file.delete()
    }
}

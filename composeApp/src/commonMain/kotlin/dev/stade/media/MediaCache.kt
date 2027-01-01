package dev.stade.media

expect fun mediaCacheName(bytes: ByteArray): String

expect fun clearMediaCaches()

expect fun clearCopiedPictures()

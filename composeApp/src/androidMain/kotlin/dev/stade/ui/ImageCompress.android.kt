package dev.stade.ui

actual fun compressAvatar(bytes: ByteArray): ByteArray = jpegWithin(bytes, AVATAR_MAX_DIM, 85) ?: bytes

actual fun compressWallpaper(bytes: ByteArray): ByteArray = jpegWithin(bytes, WALLPAPER_MAX_DIM, 80) ?: bytes

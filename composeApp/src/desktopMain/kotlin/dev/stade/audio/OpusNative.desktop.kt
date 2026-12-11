package dev.stade.audio

import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions
import java.security.MessageDigest

private const val OPUS_NATIVE_RESOURCES = "dev/stade/audio/native"

internal actual fun loadOpusNative() {
    val platform = desktopOpusPlatform()
    val relative = "desktop/$platform/libstade_opus.dylib"
    val loader = OpusNative::class.java.classLoader
    val manifest = loader.getResourceAsStream("$OPUS_NATIVE_RESOURCES/opus-native.sha256")?.use { it.readBytes().decodeToString() }
        ?: throw UnsatisfiedLinkError("Opus native manifest is missing")
    val expected = manifest.lineSequence()
        .map { it.trim().split(Regex("\\s+")) }
        .firstOrNull { it.size == 2 && it[1] == relative }
        ?.get(0)
        ?: throw UnsatisfiedLinkError("Opus native library is not packaged for $platform")
    val bytes = loader.getResourceAsStream("$OPUS_NATIVE_RESOURCES/$relative")?.use { it.readBytes() }
        ?: throw UnsatisfiedLinkError("Opus native library resource is missing for $platform")
    if (sha256Hex(bytes) != expected) throw SecurityException("Opus native library hash mismatch for $platform")
    val directory = Files.createTempDirectory("stade-opus-", PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rwx------")))
    val library = directory.resolve("libstade_opus.dylib")
    try {
        Files.write(library, bytes)
        if (sha256Hex(Files.readAllBytes(library)) != expected) throw SecurityException("Extracted Opus native library hash mismatch")
        System.load(library.toAbsolutePath().toString())
    } finally {
        Files.deleteIfExists(library)
        Files.deleteIfExists(directory)
    }
}

private fun desktopOpusPlatform(): String {
    val os = System.getProperty("os.name").orEmpty().lowercase()
    val arch = System.getProperty("os.arch").orEmpty().lowercase()
    if (!os.contains("mac")) throw UnsatisfiedLinkError("Opus native library is not available for $os")
    return when (arch) {
        "aarch64", "arm64" -> "macos-arm64"
        "x86_64", "amd64" -> "macos-x64"
        else -> throw UnsatisfiedLinkError("Opus native library is not available for $os $arch")
    }
}

private fun sha256Hex(bytes: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

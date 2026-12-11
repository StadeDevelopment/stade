package dev.stade.audio

import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.nio.file.Paths
import java.nio.file.StandardOpenOption
import java.nio.file.attribute.AclEntry
import java.nio.file.attribute.AclEntryFlag
import java.nio.file.attribute.AclEntryPermission
import java.nio.file.attribute.AclEntryType
import java.nio.file.attribute.AclFileAttributeView
import java.nio.file.attribute.FileAttribute
import java.nio.file.attribute.PosixFilePermissions
import java.security.MessageDigest

private const val OPUS_NATIVE_RESOURCES = "dev/stade/audio/native"

private enum class DesktopOs { MAC, LINUX, WINDOWS }

private class DesktopOpusPlatform(val os: DesktopOs, val directory: String, val fileName: String)

internal actual fun loadOpusNative() {
    val platform = desktopOpusPlatform()
    val relative = "desktop/${platform.directory}/${platform.fileName}"
    val loader = OpusNative::class.java.classLoader
    val manifest = loader.getResourceAsStream("$OPUS_NATIVE_RESOURCES/opus-native.sha256")?.use { it.readBytes().decodeToString() }
        ?: throw UnsatisfiedLinkError("Opus native manifest is missing")
    val expected = manifest.lineSequence()
        .map { it.trim().split(Regex("\\s+")) }
        .filter { it.size == 2 && it[1] == relative }
        .singleOrNull()
        ?.get(0)
        ?.takeIf { it.matches(Regex("[0-9a-f]{64}")) }
        ?: throw UnsatisfiedLinkError("Opus native library is not packaged for ${platform.directory}")
    val bytes = loader.getResourceAsStream("$OPUS_NATIVE_RESOURCES/$relative")?.use { it.readBytes() }
        ?: throw UnsatisfiedLinkError("Opus native library resource is missing for ${platform.directory}")
    if (sha256Hex(bytes) != expected) throw SecurityException("Opus native library hash mismatch for ${platform.directory}")
    when (platform.os) {
        DesktopOs.WINDOWS -> loadFromOwnerOnlyDirectory(windowsNativeDirectory(), platform.fileName, bytes, expected)
        DesktopOs.LINUX -> loadFromPrivateTemporaryDirectory(linuxNativeBase(), platform.fileName, bytes, expected)
        DesktopOs.MAC -> loadFromPrivateTemporaryDirectory(null, platform.fileName, bytes, expected)
    }
}

private fun ownerOnly() = PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rwx------"))

private fun loadFromPrivateTemporaryDirectory(base: Path?, fileName: String, bytes: ByteArray, expected: String) {
    val directory = if (base == null) {
        Files.createTempDirectory("stade-opus-", ownerOnly())
    } else {
        Files.createTempDirectory(base, "stade-opus-", ownerOnly())
    }
    val library = directory.resolve(fileName)
    try {
        Files.write(library, bytes, StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE, LinkOption.NOFOLLOW_LINKS)
        if (nativeFileHash(library, bytes.size) != expected) throw SecurityException("Extracted Opus native library hash mismatch")
        System.load(library.toAbsolutePath().toString())
    } finally {
        Files.deleteIfExists(library)
        Files.deleteIfExists(directory)
    }
}

private fun linuxNativeBase(): Path {
    val dataHome = System.getenv("XDG_DATA_HOME")?.takeIf { it.isNotBlank() }?.let { Paths.get(it) }?.takeIf { it.isAbsolute }
        ?: Paths.get(System.getProperty("user.home").orEmpty(), ".local", "share")
    if (!dataHome.isAbsolute) throw UnsatisfiedLinkError("No absolute data directory for the Opus native library")
    val base = dataHome.toAbsolutePath().normalize()
    Files.createDirectories(base)
    if (base.toRealPath() != base) throw SecurityException("Opus native base resolves through a link")
    return base
}

private fun windowsNativeDirectory(): Path {
    val localAppData = System.getenv("LOCALAPPDATA")?.takeIf { it.isNotBlank() }?.let { Paths.get(it) }?.takeIf { it.isAbsolute }
        ?: throw UnsatisfiedLinkError("LOCALAPPDATA is not available for the Opus native library")
    val base = localAppData.toAbsolutePath().normalize()
    if (base.toRealPath() != base) throw SecurityException("Opus native base resolves through a link")
    val owner = Files.getOwner(base, LinkOption.NOFOLLOW_LINKS)
    val ownerEntry = AclEntry.newBuilder()
        .setType(AclEntryType.ALLOW)
        .setPrincipal(owner)
        .setPermissions(AclEntryPermission.values().toSet())
        .setFlags(AclEntryFlag.FILE_INHERIT, AclEntryFlag.DIRECTORY_INHERIT)
        .build()
    val acl = object : FileAttribute<List<AclEntry>> {
        override fun name() = "acl:acl"
        override fun value() = listOf(ownerEntry)
    }
    val directory = Files.createTempDirectory(base, "stade-opus-", acl)
    val view = Files.getFileAttributeView(directory, AclFileAttributeView::class.java, LinkOption.NOFOLLOW_LINKS)
        ?: throw SecurityException("Opus native directory has no ACL support")
    if (directory.toRealPath() != directory || view.owner != owner || view.acl != listOf(ownerEntry)) {
        throw SecurityException("Opus native directory is not private")
    }
    directory.toFile().deleteOnExit()
    return directory
}

private fun loadFromOwnerOnlyDirectory(directory: Path, fileName: String, bytes: ByteArray, expected: String) {
    val library = directory.resolve(fileName.substringBeforeLast('.') + "-" + expected + "." + fileName.substringAfterLast('.'))
    Files.write(library, bytes, StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE, LinkOption.NOFOLLOW_LINKS)
    library.toFile().deleteOnExit()
    if (library.toRealPath() != library || nativeFileHash(library, bytes.size) != expected) {
        throw SecurityException("Extracted Opus native library hash mismatch")
    }
    System.load(library.toString())
}

private fun desktopOpusPlatform(): DesktopOpusPlatform {
    val os = System.getProperty("os.name").orEmpty().lowercase()
    val arch = System.getProperty("os.arch").orEmpty().lowercase()
    val x64 = arch == "x86_64" || arch == "amd64"
    return when {
        os.contains("mac") && (arch == "aarch64" || arch == "arm64") -> DesktopOpusPlatform(DesktopOs.MAC, "macos-arm64", "libstade_opus.dylib")
        os.contains("mac") && x64 -> DesktopOpusPlatform(DesktopOs.MAC, "macos-x64", "libstade_opus.dylib")
        os.contains("linux") && x64 -> DesktopOpusPlatform(DesktopOs.LINUX, "linux-x64", "libstade_opus.so")
        os.startsWith("windows") && x64 -> DesktopOpusPlatform(DesktopOs.WINDOWS, "windows-x64", "stade_opus.dll")
        else -> throw UnsatisfiedLinkError("Opus native library is not available for $os $arch")
    }
}

private fun nativeFileHash(path: Path, expectedSize: Int): String? =
    Files.newInputStream(path, StandardOpenOption.READ, LinkOption.NOFOLLOW_LINKS).use { input ->
        val bytes = input.readNBytes(expectedSize)
        if (bytes.size == expectedSize && input.read() == -1) sha256Hex(bytes) else null
    }

private fun sha256Hex(bytes: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

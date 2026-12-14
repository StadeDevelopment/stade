package dev.stade.transport.tor

import java.io.File
import java.security.MessageDigest
import java.util.Locale

internal data class TorResourceEntry(
    val relativePath: String,
    val size: Long,
    val executable: Boolean,
    val sha256: String
)

internal const val TOR_MARKER_FORMAT = "v4"

internal fun torExtractionMarker(
    platformKey: String,
    bundleVersion: String,
    entries: List<TorResourceEntry>
): String {
    val manifest = entries
        .sortedBy { it.relativePath }
        .joinToString("\n") { "${it.relativePath}:${it.size}:${it.sha256}" }
    val digest = MessageDigest.getInstance("SHA-256").digest(manifest.toByteArray(Charsets.UTF_8))
    val hex = digest.joinToString("") { byte -> "%02x".format(byte) }
    return "$TOR_MARKER_FORMAT-$platformKey-$bundleVersion-$hex"
}

internal object TorBinaryLoader {

    private const val UNKNOWN_BUNDLE_VERSION = "unknown"
    private const val BUNDLE_VERSION_RESOURCE = ".bundle-version"
    private const val DIGEST_BUFFER = 64 * 1024

    fun prepare(appRoot: File): TorLayout = prepare(appRoot, SystemMacCodeSigner, MacTorPins::forBundle)

    internal fun prepare(
        appRoot: File,
        signer: MacCodeSigner,
        pinsFor: (String, String) -> List<MacTorPin>?
    ): TorLayout {
        val plat = detectPlatformKey()
        val resourcePath = "/tor/$plat"
        val targetRoot = File(appRoot, "tor/$plat")
        if (!targetRoot.exists()) targetRoot.mkdirs()
        val torRunDir = File(targetRoot, "bin")

        val entries = listResourceEntries(resourcePath)
        if (entries.isEmpty()) {
            error("Embedded Tor binaries missing for platform '$plat' (expected resources at $resourcePath). Did the Gradle task downloadTorBinaries run?")
        }

        val bundleVersion = readBundleVersion(resourcePath)
        val verifier = macVerifier(plat, bundleVersion, resourcePath, signer, pinsFor)
        val markerVersionFile = File(targetRoot, ".extracted")
        val expectedMarker = torExtractionMarker(plat, bundleVersion, entries)
        val markerMatches = markerVersionFile.exists() &&
            runCatching { markerVersionFile.readText().trim() }.getOrNull() == expectedMarker
        val intact = markerMatches && locateTorExecutable(torRunDir) != null &&
            extractionIntact(torRunDir, entries, verifier)

        if (!intact) {
            if (markerVersionFile.exists() && !markerVersionFile.delete()) {
                error("Cannot invalidate Tor extraction marker $markerVersionFile")
            }
            extractInto(targetRoot, torRunDir, resourcePath, entries, verifier)
            if (!extractionIntact(torRunDir, entries, verifier)) {
                torRunDir.deleteRecursively()
                error("Freshly extracted Tor bundle failed its integrity check")
            }
            markerVersionFile.writeText(expectedMarker)
        }

        val torExe = locateTorExecutable(torRunDir) ?: error("Tor executable not found under $torRunDir")
        runCatching { torExe.setExecutable(true, false) }

        val dataDir = File(targetRoot, "data")
        if (!dataDir.exists()) dataDir.mkdirs()
        runCatching {
            val perms = java.nio.file.attribute.PosixFilePermissions.fromString("rwx------")
            java.nio.file.Files.setPosixFilePermissions(dataDir.toPath(), perms)
        }
        val geoip = File(torRunDir, "data/geoip").takeIf { it.exists() }
            ?: File(torRunDir, "geoip").takeIf { it.exists() }
        val geoip6 = File(torRunDir, "data/geoip6").takeIf { it.exists() }
            ?: File(torRunDir, "geoip6").takeIf { it.exists() }
        val obfs4Exe = locateObfs4Executable(torRunDir)
        runCatching { obfs4Exe?.setExecutable(true, false) }
        return TorLayout(torRunDir, torExe, dataDir, geoip, geoip6, obfs4Exe)
    }

    private fun extractInto(
        targetRoot: File,
        torRunDir: File,
        resourcePath: String,
        entries: List<TorResourceEntry>,
        verifier: MacTorBinaryVerifier?
    ) {
        val staging = File(targetRoot, "bin.staging")
        staging.deleteRecursively()
        if (!staging.mkdirs()) error("Cannot create Tor staging directory $staging")

        entries.forEach { entry ->
            val out = File(staging, entry.relativePath)
            out.parentFile?.mkdirs()
            val written = javaClass.getResourceAsStream("$resourcePath/${entry.relativePath}")
                ?.use { input -> out.outputStream().use { output -> input.copyTo(output) } }
                ?: error("Resource missing: $resourcePath/${entry.relativePath}")
            if (entry.size >= 0L && written != entry.size) {
                staging.deleteRecursively()
                error("Truncated Tor resource ${entry.relativePath}: wrote $written of ${entry.size} bytes")
            }
            if (fileSha256(out) != entry.sha256) {
                staging.deleteRecursively()
                error("Tor resource ${entry.relativePath} changed during extraction")
            }
            if (entry.executable) {
                runCatching { out.setExecutable(true, false) }
            }
        }

        if (verifier != null) {
            try {
                verifier.signStaged(staging)
            } catch (failure: MacTorSigningException) {
                staging.deleteRecursively()
                throw failure
            }
        }
        if (locateTorExecutable(staging) == null) {
            staging.deleteRecursively()
            error("Staged Tor bundle has no executable under $staging")
        }

        val previous = File(targetRoot, "bin.previous")
        previous.deleteRecursively()
        if (torRunDir.exists() && !torRunDir.renameTo(previous)) {
            torRunDir.deleteRecursively()
        }
        if (!staging.renameTo(torRunDir)) {
            staging.deleteRecursively()
            error("Cannot activate staged Tor bundle at $torRunDir")
        }
        previous.deleteRecursively()
    }

    private fun readBundleVersion(resourcePath: String): String =
        runCatching {
            javaClass.getResourceAsStream("$resourcePath/$BUNDLE_VERSION_RESOURCE")
                ?.use { it.readBytes().toString(Charsets.UTF_8).trim() }
                ?.takeIf { it.isNotEmpty() }
        }.getOrNull() ?: UNKNOWN_BUNDLE_VERSION

    private fun macVerifier(
        platformKey: String,
        bundleVersion: String,
        resourcePath: String,
        signer: MacCodeSigner,
        pinsFor: (String, String) -> List<MacTorPin>?
    ): MacTorBinaryVerifier? {
        if (!platformKey.startsWith("macos-")) return null
        val pins = pinsFor(platformKey, bundleVersion)
            ?: throw MacTorSigningException("No verified signing pins for Tor $platformKey $bundleVersion")
        return MacTorBinaryVerifier(pins, signer) { relativePath ->
            javaClass.getResourceAsStream("$resourcePath/$relativePath")?.use { it.readBytes() }
                ?: throw MacTorSigningException("Pinned Tor resource $relativePath is missing")
        }
    }

    private fun extractionIntact(
        torRunDir: File,
        entries: List<TorResourceEntry>,
        verifier: MacTorBinaryVerifier?
    ): Boolean {
        if (!torRunDir.isDirectory) return false
        val present = torRunDir.walkTopDown()
            .filter { it.isFile || (!it.isDirectory && it != torRunDir) }
            .map { it.relativeTo(torRunDir).path.replace(File.separatorChar, '/') }
            .toSet()
        if (present != entries.map { it.relativePath }.toSet()) return false
        val pinned = verifier?.pinnedPaths.orEmpty()
        val unpinnedIntact = entries.filter { it.relativePath !in pinned }.all { entry ->
            val file = File(torRunDir, entry.relativePath)
            !java.nio.file.Files.isSymbolicLink(file.toPath()) && fileSha256(file) == entry.sha256
        }
        if (!unpinnedIntact) return false
        if (pinned.any { java.nio.file.Files.isSymbolicLink(File(torRunDir, it).toPath()) }) return false
        return verifier == null || runCatching { verifier.verifyExtracted(torRunDir) }.isSuccess
    }

    private fun fileSha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(DIGEST_BUFFER)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun streamSha256(open: () -> java.io.InputStream?): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val stream = open() ?: error("Tor resource stream unavailable")
        stream.use { input ->
            val buffer = ByteArray(DIGEST_BUFFER)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun locateObfs4Executable(dir: File): File? {
        val candidates = listOf(
            File(dir, "tor/pluggable_transports/lyrebird.exe"),
            File(dir, "tor/pluggable_transports/lyrebird"),
            File(dir, "pluggable_transports/lyrebird.exe"),
            File(dir, "pluggable_transports/lyrebird")
        )
        return candidates.firstOrNull { it.isFile }
    }

    fun detectPlatformKey(): String {
        val osRaw = System.getProperty("os.name").lowercase(Locale.ROOT)
        val archRaw = System.getProperty("os.arch").lowercase(Locale.ROOT)
        val os = when {
            osRaw.contains("win") -> "windows"
            osRaw.contains("mac") || osRaw.contains("darwin") -> "macos"
            osRaw.contains("nux") || osRaw.contains("nix") -> "linux"
            else -> error("Unsupported OS for embedded Tor: $osRaw")
        }
        val arch = when {
            archRaw.contains("aarch64") || archRaw.contains("arm64") -> "aarch64"
            archRaw.contains("64") -> "x86_64"
            else -> error("Unsupported arch for embedded Tor: $archRaw")
        }
        if (os == "windows" && arch != "x86_64") error("Embedded Tor only ships windows-x86_64")
        if (os == "linux" && arch != "x86_64") error("Embedded Tor only ships linux-x86_64")
        return "$os-$arch"
    }

    private fun locateTorExecutable(dir: File): File? {
        val candidates = listOf(
            File(dir, "tor/tor.exe"),
            File(dir, "tor/tor"),
            File(dir, "tor.exe"),
            File(dir, "tor")
        )
        return candidates.firstOrNull { it.isFile }
    }

    private fun listResourceEntries(resourcePath: String): List<TorResourceEntry> {
        val url = javaClass.getResource(resourcePath) ?: return emptyList()
        val proto = url.protocol
        val collected = mutableListOf<TorResourceEntry>()
        if (proto == "file") {
            val rootFile = java.nio.file.Paths.get(url.toURI()).toFile()
            rootFile.walkTopDown().filter { it.isFile }.forEach { f ->
                val rel = f.relativeTo(rootFile).path.replace(File.separatorChar, '/')
                collected += TorResourceEntry(rel, f.length(), isExecutableName(rel), streamSha256 { f.inputStream() })
            }
        } else if (proto == "jar") {
            val spec = url.toString()
            val bang = spec.indexOf("!/")
            val jarPath = spec.substring("jar:file:".length, bang)
            val inside = spec.substring(bang + 2).trimEnd('/')
            java.util.jar.JarFile(java.io.File(java.net.URLDecoder.decode(jarPath, Charsets.UTF_8))).use { jar ->
                val entries = jar.entries()
                while (entries.hasMoreElements()) {
                    val e = entries.nextElement()
                    if (e.isDirectory) continue
                    val name = e.name
                    if (!name.startsWith("$inside/")) continue
                    val rel = name.substring(inside.length + 1)
                    collected += TorResourceEntry(rel, e.size, isExecutableName(rel), streamSha256 { jar.getInputStream(e) })
                }
            }
        }
        return collected
    }

    private fun isExecutableName(rel: String): Boolean {
        val name = rel.substringAfterLast('/')
        if (name.equals("tor", ignoreCase = true)) return true
        if (name.equals("tor.exe", ignoreCase = true)) return true
        if (name.equals("lyrebird", ignoreCase = true)) return true
        if (name.equals("lyrebird.exe", ignoreCase = true)) return true
        if (name.endsWith(".so") || name.contains(".so.") || name.endsWith(".dylib")) return true
        return false
    }
}

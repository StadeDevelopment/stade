package dev.stade.transport.tor

import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.concurrent.TimeUnit

internal enum class MacTorSigning { ADHOC_SIGN_UNSIGNED, KEEP_EXISTING_SIGNATURE }

internal data class MacTorPin(val relativePath: String, val sha256: String, val signing: MacTorSigning)

internal object MacTorPins {
    private const val VERIFIED_BUNDLE_VERSION = "15.0.26"

    private val macosAarch64 = listOf(
        MacTorPin(
            "tor/tor",
            "4dff5c07436c790db0f9ad1ad592db969afc4c638d5400d4d6b1e4ff5589ca46",
            MacTorSigning.KEEP_EXISTING_SIGNATURE
        ),
        MacTorPin(
            "tor/libevent-2.1.7.dylib",
            "1f460c70961abd268efe33334b71804c895ae2f52df1a6b58bf63dea86332f54",
            MacTorSigning.KEEP_EXISTING_SIGNATURE
        ),
        MacTorPin(
            "tor/pluggable_transports/lyrebird",
            "dcf82524074e593f4d993c4f3df35c4f2bdde2603eeec6e740746c573622bf42",
            MacTorSigning.KEEP_EXISTING_SIGNATURE
        )
    )

    private val macosX86_64 = listOf(
        MacTorPin(
            "tor/tor",
            "9dd37b9f85200941c73596a21849153a99a2988f90749a00abd4ee2200791da0",
            MacTorSigning.KEEP_EXISTING_SIGNATURE
        ),
        MacTorPin(
            "tor/libevent-2.1.7.dylib",
            "22b2ad04d27a77ddff3f798ffcbb20e3e448cc17dffeeec6094353ab693685fd",
            MacTorSigning.KEEP_EXISTING_SIGNATURE
        ),
        MacTorPin(
            "tor/pluggable_transports/lyrebird",
            "bd6ef852268703edda2b0993cb155a8bcec6386d90a6bbf3c4dece6915405204",
            MacTorSigning.KEEP_EXISTING_SIGNATURE
        )
    )

    private val verifiedPlatforms = mapOf(
        "macos-aarch64" to macosAarch64,
        "macos-x86_64" to macosX86_64
    )

    fun forBundle(platformKey: String, bundleVersion: String): List<MacTorPin>? =
        if (bundleVersion == VERIFIED_BUNDLE_VERSION) verifiedPlatforms[platformKey] else null
}

internal interface MacCodeSigner {
    fun verifiesStrictly(file: File): Boolean
    fun signAdhoc(file: File): Boolean
}

internal object SystemMacCodeSigner : MacCodeSigner {
    private const val CODESIGN = "/usr/bin/codesign"
    private const val TIMEOUT_SECONDS = 120L

    override fun verifiesStrictly(file: File): Boolean =
        succeeds(listOf(CODESIGN, "--verify", "--strict", file.absolutePath))

    override fun signAdhoc(file: File): Boolean =
        succeeds(listOf(CODESIGN, "--sign", "-", file.absolutePath))

    private fun succeeds(command: List<String>): Boolean {
        val process = ProcessBuilder(command)
            .redirectErrorStream(true)
            .redirectOutput(ProcessBuilder.Redirect.DISCARD)
            .start()
        if (!process.waitFor(TIMEOUT_SECONDS, TimeUnit.SECONDS)) {
            process.destroyForcibly()
            return false
        }
        return process.exitValue() == 0
    }
}

internal class MacTorSigningException(message: String) : IllegalStateException(message)

internal class MacTorBinaryVerifier(
    private val pins: List<MacTorPin>,
    private val signer: MacCodeSigner,
    private val resourceBytes: (String) -> ByteArray
) {
    val pinnedPaths: Set<String> = pins.map { it.relativePath }.toSet()

    fun signStaged(staging: File): Map<String, String> {
        val signedHashes = linkedMapOf<String, String>()
        for (pin in pins) {
            val original = pinnedResource(pin)
            val file = File(staging, pin.relativePath)
            if (!file.isFile || !file.readBytes().contentEquals(original)) {
                fail("Staged Tor file ${pin.relativePath} differs from the verified resource")
            }
            when (pin.signing) {
                MacTorSigning.ADHOC_SIGN_UNSIGNED -> {
                    if (signer.verifiesStrictly(file)) {
                        fail("Tor file ${pin.relativePath} already carries a signature and is not re-signed")
                    }
                    if (!signer.signAdhoc(file)) fail("codesign failed for Tor file ${pin.relativePath}")
                    requireOnlySignatureAdded(pin, original, file)
                }
                MacTorSigning.KEEP_EXISTING_SIGNATURE -> {
                    if (!signer.verifiesStrictly(file)) fail("Existing signature of ${pin.relativePath} does not verify")
                }
            }
            signedHashes[pin.relativePath] = sha256Hex(file.readBytes())
        }
        return signedHashes
    }

    fun verifyExtracted(root: File) {
        for (pin in pins) {
            val original = pinnedResource(pin)
            val file = File(root, pin.relativePath)
            if (!file.isFile) fail("Extracted Tor file ${pin.relativePath} is missing")
            when (pin.signing) {
                MacTorSigning.ADHOC_SIGN_UNSIGNED -> requireOnlySignatureAdded(pin, original, file)
                MacTorSigning.KEEP_EXISTING_SIGNATURE -> {
                    if (!file.readBytes().contentEquals(original)) fail("Extracted Tor file ${pin.relativePath} was modified")
                    if (!signer.verifiesStrictly(file)) fail("Signature of ${pin.relativePath} does not verify")
                }
            }
        }
    }

    private fun requireOnlySignatureAdded(pin: MacTorPin, original: ByteArray, file: File) {
        if (!MachOSignatureDelta.onlySignatureAdded(original, file.readBytes())) {
            fail("Tor file ${pin.relativePath} changed outside its code signature")
        }
        if (!signer.verifiesStrictly(file)) fail("Strict signature verification failed for ${pin.relativePath}")
    }

    private fun pinnedResource(pin: MacTorPin): ByteArray {
        val bytes = resourceBytes(pin.relativePath)
        if (sha256Hex(bytes) != pin.sha256) fail("Tor resource ${pin.relativePath} does not match its pinned SHA-256")
        return bytes
    }

    private fun fail(message: String): Nothing = throw MacTorSigningException(message)
}

internal object MachOSignatureDelta {
    private const val MH_MAGIC_64 = 0xfeedfacf.toInt()
    private const val HEADER_SIZE = 32
    private const val LC_SEGMENT_64 = 0x19
    private const val LC_CODE_SIGNATURE = 0x1d
    private const val SIGNATURE_COMMAND_SIZE = 16
    private const val LINKEDIT = "__LINKEDIT"

    fun onlySignatureAdded(original: ByteArray, signed: ByteArray): Boolean =
        runCatching { compare(original, signed) }.getOrDefault(false)

    private fun compare(original: ByteArray, signed: ByteArray): Boolean {
        if (original.size < HEADER_SIZE || signed.size < original.size) return false
        val before = ByteBuffer.wrap(original).order(ByteOrder.LITTLE_ENDIAN)
        val after = ByteBuffer.wrap(signed).order(ByteOrder.LITTLE_ENDIAN)
        if (before.getInt(0) != MH_MAGIC_64 || after.getInt(0) != MH_MAGIC_64) return false
        if (!same(original, signed, 4, 16) || !same(original, signed, 24, HEADER_SIZE)) return false
        val commandCount = before.getInt(16)
        val commandBytes = before.getInt(20)
        if (after.getInt(16) != commandCount + 1 || after.getInt(20) != commandBytes + SIGNATURE_COMMAND_SIZE) return false
        val commandsEnd = HEADER_SIZE + commandBytes
        var offset = HEADER_SIZE
        var linkeditFileOffset = -1L
        var linkeditCommand = -1
        repeat(commandCount) {
            val command = before.getInt(offset)
            val size = before.getInt(offset + 4)
            if (size < 8 || offset + size > commandsEnd) return false
            if (command == LC_CODE_SIGNATURE) return false
            if (after.getInt(offset) != command || after.getInt(offset + 4) != size) return false
            if (command == LC_SEGMENT_64 && segmentName(original, offset) == LINKEDIT) {
                if (!same(original, signed, offset, offset + 32)) return false
                if (!same(original, signed, offset + 40, offset + 48)) return false
                if (!same(original, signed, offset + 56, offset + size)) return false
                if (java.lang.Long.compareUnsigned(after.getLong(offset + 32), before.getLong(offset + 32)) < 0) return false
                if (java.lang.Long.compareUnsigned(after.getLong(offset + 48), before.getLong(offset + 48)) < 0) return false
                linkeditFileOffset = before.getLong(offset + 40)
                linkeditCommand = offset
            } else if (!same(original, signed, offset, offset + size)) {
                return false
            }
            offset += size
        }
        if (linkeditCommand < 0 || offset != commandsEnd) return false
        if (after.getInt(offset) != LC_CODE_SIGNATURE || after.getInt(offset + 4) != SIGNATURE_COMMAND_SIZE) return false
        if (!zero(original, offset, offset + SIGNATURE_COMMAND_SIZE)) return false
        val dataOffset = after.getInt(offset + 8).toLong() and 0xffffffffL
        val dataSize = after.getInt(offset + 12).toLong() and 0xffffffffL
        if (dataOffset < original.size || dataSize == 0L || dataOffset + dataSize != signed.size.toLong()) return false
        if (after.getLong(linkeditCommand + 48) != dataOffset + dataSize - linkeditFileOffset) return false
        if (!same(original, signed, offset + SIGNATURE_COMMAND_SIZE, original.size)) return false
        return zero(signed, original.size, dataOffset.toInt())
    }

    private fun segmentName(bytes: ByteArray, commandOffset: Int): String =
        String(bytes, commandOffset + 8, 16, Charsets.US_ASCII).trimEnd('\u0000')

    private fun same(first: ByteArray, second: ByteArray, from: Int, to: Int): Boolean {
        if (to < from || to > first.size || to > second.size) return false
        for (index in from until to) if (first[index] != second[index]) return false
        return true
    }

    private fun zero(bytes: ByteArray, from: Int, to: Int): Boolean {
        if (to < from || to > bytes.size) return false
        for (index in from until to) if (bytes[index] != 0.toByte()) return false
        return true
    }
}

internal fun sha256Hex(bytes: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

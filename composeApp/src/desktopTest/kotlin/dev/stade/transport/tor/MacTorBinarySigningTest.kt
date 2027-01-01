package dev.stade.transport.tor

import java.io.File
import java.io.RandomAccessFile
import java.nio.file.Files
import org.junit.Assume.assumeTrue
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

private class RecordingSigner(
    private val delegate: MacCodeSigner = SystemMacCodeSigner,
    private val signOutcome: (File, MacCodeSigner) -> Boolean = { file, real -> real.signAdhoc(file) },
    private val verifyOutcome: (File, MacCodeSigner) -> Boolean = { file, real -> real.verifiesStrictly(file) }
) : MacCodeSigner {
    val signed = mutableListOf<String>()

    override fun verifiesStrictly(file: File): Boolean = verifyOutcome(file, delegate)

    override fun signAdhoc(file: File): Boolean {
        signed += file.name
        return signOutcome(file, delegate)
    }
}

class MacTorBinarySigningTest {
    private lateinit var appRoot: File
    private val platform = TorBinaryLoader.detectPlatformKey()
    private val resourceRoot = "/tor/$platform"

    @BeforeTest
    fun setUp() {
        assumeTrue(System.getProperty("os.name").lowercase().contains("mac"))
        assumeTrue(platform == "macos-aarch64" || platform == "macos-x86_64")
        assumeTrue(javaClass.getResource("$resourceRoot/tor/tor") != null)
        appRoot = Files.createTempDirectory("synthetic-tor-root").toFile()
    }

    @AfterTest
    fun tearDown() {
        if (::appRoot.isInitialized) appRoot.deleteRecursively()
    }

    private fun resource(relativePath: String): ByteArray =
        javaClass.getResourceAsStream("$resourceRoot/$relativePath")!!.use { it.readBytes() }

    private fun bin(relativePath: String) = File(appRoot, "tor/$platform/bin/$relativePath")

    private fun marker() = File(appRoot, "tor/$platform/.extracted")

    private fun flipByte(file: File, position: Long) {
        RandomAccessFile(file, "rw").use { handle ->
            handle.seek(position)
            val value = handle.read()
            handle.seek(position)
            handle.write(value xor 0x5a)
        }
    }

    private fun signatureOffset(file: File): Long {
        val bytes = file.readBytes()
        val buffer = java.nio.ByteBuffer.wrap(bytes).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        var offset = 32
        repeat(buffer.getInt(16)) {
            if (buffer.getInt(offset) == 0x1d) return buffer.getInt(offset + 8).toLong() and 0xffffffffL
            offset += buffer.getInt(offset + 4)
        }
        error("no code signature")
    }

    @Test
    fun `extraction keeps every pinned Developer ID binary byte for byte and signs nothing`() {
        val signer = RecordingSigner()
        val layout = TorBinaryLoader.prepare(appRoot, signer, MacTorPins::forBundle)
        assertTrue(signer.signed.isEmpty())
        for (path in listOf("tor/tor", "tor/libevent-2.1.7.dylib", "tor/pluggable_transports/lyrebird")) {
            assertTrue(resource(path).contentEquals(bin(path).readBytes()), path)
            assertTrue(SystemMacCodeSigner.verifiesStrictly(bin(path)), path)
        }
        for (path in listOf("tor/pluggable_transports/conjure-client", "data/geoip")) {
            assertTrue(resource(path).contentEquals(bin(path).readBytes()), path)
        }
        assertEquals(bin("tor/tor").canonicalFile, layout.executable.canonicalFile)
        assertTrue(marker().readText().startsWith("$TOR_MARKER_FORMAT-$platform-15.0.26-"))
    }

    @Test
    fun `verified extraction is reused without signing again`() {
        TorBinaryLoader.prepare(appRoot, RecordingSigner(), MacTorPins::forBundle)
        val modified = bin("tor/tor").lastModified()
        val second = RecordingSigner()
        TorBinaryLoader.prepare(appRoot, second, MacTorPins::forBundle)
        assertTrue(second.signed.isEmpty())
        assertEquals(modified, bin("tor/tor").lastModified())
    }

    @Test
    fun `tampered executable content is replaced before use`() {
        TorBinaryLoader.prepare(appRoot, RecordingSigner(), MacTorPins::forBundle)
        flipByte(bin("tor/tor"), 4096L)
        val second = RecordingSigner()
        TorBinaryLoader.prepare(appRoot, second, MacTorPins::forBundle)
        assertTrue(second.signed.isEmpty())
        assertTrue(resource("tor/tor").contentEquals(bin("tor/tor").readBytes()))
    }

    @Test
    fun `corrupted signature blob is detected and replaced`() {
        TorBinaryLoader.prepare(appRoot, RecordingSigner(), MacTorPins::forBundle)
        val dylib = bin("tor/libevent-2.1.7.dylib")
        flipByte(dylib, signatureOffset(dylib) + 64L)
        assertFalse(SystemMacCodeSigner.verifiesStrictly(dylib))
        TorBinaryLoader.prepare(appRoot, RecordingSigner(), MacTorPins::forBundle)
        assertTrue(resource("tor/libevent-2.1.7.dylib").contentEquals(dylib.readBytes()))
        assertTrue(SystemMacCodeSigner.verifiesStrictly(dylib))
    }

    @Test
    fun `tampered developer signed transport and planted files are replaced`() {
        TorBinaryLoader.prepare(appRoot, RecordingSigner(), MacTorPins::forBundle)
        flipByte(bin("tor/pluggable_transports/lyrebird"), 8192L)
        bin("tor/libplanted.dylib").writeBytes(byteArrayOf(1, 2, 3))
        TorBinaryLoader.prepare(appRoot, RecordingSigner(), MacTorPins::forBundle)
        assertTrue(resource("tor/pluggable_transports/lyrebird").contentEquals(bin("tor/pluggable_transports/lyrebird").readBytes()))
        assertFalse(bin("tor/libplanted.dylib").exists())
    }

    @Test
    fun `wrong pinned hash fails closed before signing`() {
        val signer = RecordingSigner()
        val wrongPins: (String, String) -> List<MacTorPin>? = { platform, version ->
            MacTorPins.forBundle(platform, version)!!.map {
                if (it.relativePath == "tor/tor") it.copy(sha256 = "0".repeat(64)) else it
            }
        }
        assertFailsWith<MacTorSigningException> { TorBinaryLoader.prepare(appRoot, signer, wrongPins) }
        assertTrue(signer.signed.isEmpty())
        assertFalse(bin("tor/tor").exists())
        assertFalse(File(appRoot, "tor/$platform/bin.staging").exists())
        assertFalse(marker().exists())
    }

    @Test
    fun `missing pins for a macOS bundle fail closed`() {
        assertFailsWith<MacTorSigningException> {
            TorBinaryLoader.prepare(appRoot, RecordingSigner()) { _, _ -> null }
        }
        assertFalse(bin("tor/tor").exists())
    }

    @Test
    fun `pinned binary whose signature does not verify fails closed`() {
        val signer = RecordingSigner(verifyOutcome = { file, real -> file.name != "tor" && real.verifiesStrictly(file) })
        assertFailsWith<MacTorSigningException> { TorBinaryLoader.prepare(appRoot, signer, MacTorPins::forBundle) }
        assertTrue(signer.signed.isEmpty())
        assertFalse(bin("tor/tor").exists())
        assertFalse(File(appRoot, "tor/$platform/bin.staging").exists())
        assertFalse(marker().exists())
    }

    @Test
    fun `ad hoc pin on an already signed binary fails closed without re-signing`() {
        val signer = RecordingSigner()
        val adhocPins: (String, String) -> List<MacTorPin>? = { platform, version ->
            MacTorPins.forBundle(platform, version)!!.map {
                if (it.relativePath == "tor/tor") it.copy(signing = MacTorSigning.ADHOC_SIGN_UNSIGNED) else it
            }
        }
        assertFailsWith<MacTorSigningException> { TorBinaryLoader.prepare(appRoot, signer, adhocPins) }
        assertTrue(signer.signed.isEmpty())
        assertFalse(bin("tor/tor").exists())
    }

    @Test
    fun `failed re-extraction after tampering keeps the tampered binary out of use`() {
        TorBinaryLoader.prepare(appRoot, RecordingSigner(), MacTorPins::forBundle)
        flipByte(bin("tor/tor"), 4096L)
        assertFailsWith<MacTorSigningException> {
            TorBinaryLoader.prepare(
                appRoot,
                RecordingSigner(verifyOutcome = { file, real -> file.name != "tor" && real.verifiesStrictly(file) }),
                MacTorPins::forBundle
            )
        }
        assertFalse(marker().exists())
        TorBinaryLoader.prepare(appRoot, RecordingSigner(), MacTorPins::forBundle)
        assertTrue(resource("tor/tor").contentEquals(bin("tor/tor").readBytes()))
    }

    @Test
    fun `signature delta rejects identical and non Mach-O inputs`() {
        val original = resource("tor/tor")
        assertFalse(MachOSignatureDelta.onlySignatureAdded(original, original))
        assertFalse(MachOSignatureDelta.onlySignatureAdded(byteArrayOf(1, 2, 3), byteArrayOf(1, 2, 3, 4)))
        assertFalse(MachOSignatureDelta.onlySignatureAdded(original, original.copyOf(original.size + 16)))
    }
}

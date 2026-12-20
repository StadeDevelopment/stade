package dev.stade

import java.io.File
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class InviteFileTest {

    private val invite = "STADE2-" + "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".repeat(40) + "::STD::GU3DEYJWMRRWMZRT"
    private val root: File = Files.createTempDirectory("stade-invite-file").toFile()

    private fun write(name: String, bytes: ByteArray, dir: File = root): File =
        File(dir, name).also {
            it.parentFile.mkdirs()
            it.writeBytes(bytes)
        }

    @Test
    fun `a valid invite file is read`() {
        val file = write("invite.stadeid", invite.encodeToByteArray())
        assertEquals(invite, readInviteFile(file.path))
    }

    @Test
    fun `surrounding whitespace and a byte order mark are tolerated`() {
        val file = write("bom.stadeid", byteArrayOf(0xEF.toByte(), 0xBB.toByte(), 0xBF.toByte()) + "\r\n  $invite \n".encodeToByteArray())
        assertEquals(invite, readInviteFile(file.path))
    }

    @Test
    fun `turkish characters spaces and long paths are accepted`() {
        val deep = (1..12).fold(File(root, "Çağrı Şükrü Öğün İnce ılık")) { dir, level -> File(dir, "klasör düzeyi $level ğüşiöç") }
        val file = write("Davet Ğ ş İ ı.stadeid", invite.encodeToByteArray(), deep)
        assertEquals(true, file.path.length > 300)
        assertEquals(invite, readInviteFile(file.path))
    }

    @Test
    fun `the extension check ignores case`() {
        val file = write("INVITE.STADEID", invite.encodeToByteArray())
        assertEquals(invite, readInviteFile(file.path))
    }

    @Test
    fun `an oversized file is refused without reading it whole`() {
        val big = write("big.stadeid", (invite + "A".repeat(MAX_INVITE_FILE_BYTES)).encodeToByteArray())
        assertNull(readInviteFile(big.path))
    }

    @Test
    fun `corrupt binary and invalid text are refused`() {
        assertNull(readInviteFile(write("binary.stadeid", ByteArray(512) { (it * 37).toByte() }).path))
        assertNull(readInviteFile(write("utf.stadeid", "STADE2-".encodeToByteArray() + byteArrayOf(0xC3.toByte(), 0x28)).path))
        assertNull(readInviteFile(write("other.stadeid", "hello world".encodeToByteArray()).path))
        assertNull(readInviteFile(write("prefix.stadeid", "STADE2-".encodeToByteArray()).path))
        assertNull(readInviteFile(write("empty.stadeid", ByteArray(0)).path))
        assertNull(readInviteFile(write("two.stadeid", "$invite\n$invite".encodeToByteArray()).path))
        assertNull(readInviteFile(write("control.stadeid", "STADE2-ABC\u0000DEF".encodeToByteArray()).path))
    }

    @Test
    fun `unexpected paths are refused`() {
        assertNull(readInviteFile(write("invite.txt", invite.encodeToByteArray()).path))
        assertNull(readInviteFile(File(root, "missing.stadeid").path))
        assertNull(readInviteFile(File(root, "folder.stadeid").also { it.mkdirs() }.path))
        assertNull(readInviteFile(""))
    }

    @Test
    fun `reopening the same invite gives the same result`() {
        val file = write("again.stadeid", invite.encodeToByteArray())
        assertEquals(invite, readInviteFile(file.path))
        assertEquals(invite, readInviteFile(file.path))
    }

    @Test
    fun `launch arguments pick the first readable invite`() {
        val good = write("good.stadeid", invite.encodeToByteArray())
        val bad = write("bad.stadeid", "nope".encodeToByteArray())
        assertEquals(invite, inviteFromArgs(arrayOf("-psn_0_12345", bad.path, good.path)))
        assertNull(inviteFromArgs(arrayOf("--flag", bad.path)))
        assertNull(inviteFromArgs(emptyArray()))
    }
}

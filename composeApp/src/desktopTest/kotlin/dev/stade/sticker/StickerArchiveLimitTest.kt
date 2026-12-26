package dev.stade.sticker

import dev.stade.identity.MAX_DISPLAY_NAME_LEN
import java.io.ByteArrayOutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class StickerArchiveLimitTest {
    private val png = byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 13, 10, 26, 10)

    private fun archive(vararg entries: Pair<String, ByteArray>): ByteArray {
        val out = ByteArrayOutputStream()
        ZipOutputStream(out).use { zip ->
            entries.forEach { (name, bytes) ->
                zip.putNextEntry(ZipEntry(name))
                zip.write(bytes)
                zip.closeEntry()
            }
        }
        return out.toByteArray()
    }

    private fun pack(name: String, vararg entries: Pair<String, ByteArray>): ImportedPack {
        val outcome = StickerArchive.read(name, archive(*entries))
        assertTrue(outcome is ImportSourceOutcome.Pack, "got $outcome")
        return outcome.pack
    }

    private val tooLarge = ImportSourceOutcome.Rejected(ImportRejection.TooLarge)

    @Test
    fun aSmallArchiveCannotUnpackIntoTooManyBytes() {
        val padded = png + ByteArray(1_700_000)
        val bomb = archive(*(1..45).map { "$it.png" to padded }.toTypedArray())
        assertTrue(bomb.size < 1_000_000)
        assertEquals(tooLarge, StickerArchive.read("bomb.wastickers", bomb))
    }

    @Test
    fun skippedEntriesCountTowardsTheLimit() {
        val zeros = ByteArray(70 * 1024 * 1024)
        for (name in listOf("big.bin", ".hidden", "folder/")) {
            assertEquals(tooLarge, StickerArchive.read("bomb.wastickers", archive("a.png" to png, name to zeros)), name)
        }
    }

    @Test
    fun aFullPackOfLargeStickersStillFits() {
        val sticker = png + ByteArray(400_000)
        assertEquals(120, pack("large.wastickers", *(1..120).map { "$it.png" to sticker }.toTypedArray()).images.size)
    }

    @Test
    fun namesAreShortAndClean() {
        val long = "a\u202Eb\n" + "x".repeat(5_000)
        val named = pack("p.wastickers", "title" to long.encodeToByteArray(), "author" to long.encodeToByteArray(), "a.png" to png)
        assertEquals("ab" + "x".repeat(MAX_DISPLAY_NAME_LEN - 2), named.title)
        assertEquals(named.title, named.author)
        val manifest = """{"name":"${"y".repeat(5_000)}","publisher":"${"z".repeat(5_000)}"}"""
        val described = pack("p.wastickers", "contents.json" to manifest.encodeToByteArray(), "a.png" to png)
        assertEquals(MAX_DISPLAY_NAME_LEN, described.title.length)
        assertEquals(MAX_DISPLAY_NAME_LEN, described.author.length)
        assertEquals(MAX_DISPLAY_NAME_LEN, pack("n".repeat(900) + ".wastickers", "a.png" to png).title.length)
        assertEquals("Stickers", pack("\u202E.wastickers", "a.png" to png).title)
    }
}

package dev.stade.backup

import dev.stade.crypto.platformCrypto
import dev.stade.crypto.platformPq
import dev.stade.db.DriverFactory
import dev.stade.db.StadeDb
import dev.stade.group.GroupManager
import dev.stade.group.GroupMessage
import dev.stade.message.*
import dev.stade.monero.extractMoneroPayment
import dev.stade.stadium.StadiumManager
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

private const val KEY = "7777777777777777777777777777777777777777777777777777777777777777"

private val oddBodies = listOf(
    "",
    "\u0000",
    "a\u0000b",
    "\u0001".repeat(20_000),
    "\n".repeat(20_000),
    "\uFFFD\u202E\u2066\uFEFF",
    "x".repeat(8 * 1024 * 1024),
    "${REPLY_BODY_PREFIX}99999999999:x",
    "${REPLY_BODY_PREFIX}2147483647:x",
    "${REPLY_BODY_PREFIX}-1:x",
    REPLY_BODY_PREFIX.repeat(5_000),
    "${REPLY_BODY_PREFIX}0:".repeat(5_000),
    IMAGE_BODY_PREFIX,
    IMAGE_BODY_PREFIX + "A".repeat(4 * 1024 * 1024),
    "$IMAGE_BODY_PREFIX====\n\u0000",
    "${VOICE_BODY_PREFIX}AA==",
    "${VIDEO_BODY_PREFIX}*",
    STICKER_BODY_PREFIX,
    "${VANISH_TAG_PREFIX}3:x|9",
    "${VANISH_TAG_PREFIX}2147483647:|",
    "${REACTION_BODY_PREFIX}2147483647:A",
    "monero:" + "4".repeat(95) + "?tx_amount=%&%%=%zz&tx_description=%F0%9F",
    "%".repeat(20_000)
)

class OddMessageBackupTest {

    private fun String.utf8() = encodeToByteArray().decodeToString()

    private fun read(db: StadeDb): Triple<List<Message>, List<GroupMessage>, List<String>> = runBlocking {
        val messages = MessageManager(db, platformCrypto())
        val groups = GroupManager(db, platformCrypto(), platformPq())
        val stadiums = StadiumManager(db, platformCrypto())
        assertNotNull(messages.lastMessage("peer"))
        messages.searchInChat("peer", "a")
        Triple(messages.observeMessages("peer").first(), groups.observeMessages("group").first(), stadiums.observeMessages("stadium").first().map { it.body })
    }

    @Test
    fun oddAndHugeMessagesStayReadableAndSurviveABackup() {
        val dir = Files.createTempDirectory("stade-odd").toFile()
        try {
            val targets = BackupTargets(File(dir, "stade.vault").path, File(dir, "stade.db").path, File(dir, "tor/onion.key").path)
            File(targets.vaultMetaPath).writeBytes(ByteArray(180) { it.toByte() })
            val driver = DriverFactory().create(targets.databasePath, KEY)
            val db = StadeDb(driver)
            val messages = MessageManager(db, platformCrypto())
            val groups = GroupManager(db, platformCrypto(), platformPq())
            val stadiums = StadiumManager(db, platformCrypto())
            db.stadeDbQueries.insertGroup("group", "owner", "synthetic", "token", 0, "owner")
            db.stadeDbQueries.insertStadium("stadium", "owner", "synthetic", "peer", 0, "token", 1, 1)
            oddBodies.forEachIndexed { index, body ->
                assertNotNull(messages.saveIncoming("m$index", "peer", body, index.toLong()))
                assertTrue(groups.saveIncomingGroupMessage("group", "g$index", "peer", body, index.toLong()))
                assertTrue(stadiums.handleIncomingBroadcast("stadium", "s$index", 1, body, index.toLong()))
                assertEquals(body.utf8().take(200).substringBefore('\u0000'), messages.lastMessage("peer")?.body)
            }
            driver.close()

            val archive = ByteArrayOutputStream()
            assertTrue(StadeBackup.export(archive, "synthetic passphrase".toCharArray(), targets))
            File(targets.vaultMetaPath).delete()
            File(targets.databasePath).delete()
            val outcome = StadeBackup.restore(
                ByteArrayInputStream(archive.toByteArray()), "synthetic passphrase".toCharArray(), targets, File(dir, "scratch")
            )
            assertTrue(outcome is RestoreOutcome.Restored, "$outcome")

            val restored = DriverFactory().create(targets.databasePath, KEY)
            val (direct, group, stadium) = read(StadeDb(restored))
            restored.close()
            val expected = oddBodies.map { it.utf8() }
            assertEquals(expected.map { it.length }, direct.map { it.body.length })
            assertTrue(expected == direct.map { it.body } && expected == group.map { it.body } && expected == stadium)
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun everyShownPartOfAnOddMessageCanBeRead() {
        for (body in oddBodies) {
            val message = Message("id", "peer", MessageDirection.IN, body, 0, true, true)
            val shown = listOf(
                message.type, message.displayBody, message.replyToId, message.caption, message.imageBytes(),
                message.videoBytes(), message.stickerBytes(), message.voiceOpusBytes(), message.voiceDurationMs()
            )
            assertEquals(9, shown.size)
            val group = GroupMessage("id", "group", "peer", body, 0, false, true)
            assertEquals(message.type, group.type)
            assertEquals(message.caption, group.caption)
            group.imageBytes(); group.voiceOpusBytes(); group.voiceDurationMs()
            assertTrue(previewBody(body, "photo", "voice", "video", "sticker", "old").length <= 120)
            parseVanishTag(body); parseReactionWrapper(body); parseVanishStartBody(body); parseProfileBody(body); parseAvatarBody(body)
            extractMoneroPayment(body)
        }
    }
}

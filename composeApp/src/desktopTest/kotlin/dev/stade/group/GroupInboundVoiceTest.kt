package dev.stade.group

import dev.stade.message.MAX_ATTACHMENT_BYTES
import dev.stade.message.VOICE_BODY_PREFIX
import dev.stade.message.encodeVoiceBody
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertNull

class GroupInboundVoiceTest {
    private fun received(body: String) = GroupMessage("m", "g", "s", body, 0, isOwn = false, isRead = false)

    @Test
    fun aVoiceMessageIsReadAsBefore() {
        val stream = ByteArray(780_000) { it.toByte() }
        val message = received(encodeVoiceBody(stream, 300_000))
        assertContentEquals(stream, message.voiceOpusBytes())
        assertEquals(300_000, message.voiceDurationMs())
    }

    @Test
    fun anOversizedVoiceMessageIsRefused() {
        val message = received(encodeVoiceBody(ByteArray(MAX_ATTACHMENT_BYTES), 1_000))
        assertNull(message.voiceOpusBytes())
        assertNull(message.voiceDurationMs())
    }

    @Test
    fun aVoiceMessageWithoutAHeaderIsRefused() {
        assertNull(received(VOICE_BODY_PREFIX + "AAA=").voiceOpusBytes())
        assertNull(received(VOICE_BODY_PREFIX + "AAA=").voiceDurationMs())
    }
}

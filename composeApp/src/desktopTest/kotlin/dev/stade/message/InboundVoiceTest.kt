package dev.stade.message

import dev.stade.stadium.StadiumMessage
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertNull

class InboundVoiceTest {
    private fun direct(body: String) = Message("m", "c", MessageDirection.IN, body, 0, true, false)
    private fun stadium(body: String) = StadiumMessage("m", "s", body, 0, false)

    @Test
    fun aVoiceMessageIsReadAsBefore() {
        val stream = ByteArray(780_000) { it.toByte() }
        val body = encodeVoiceBody(stream, 300_000)
        assertContentEquals(stream, direct(body).voiceOpusBytes())
        assertEquals(300_000, direct(body).voiceDurationMs())
        assertContentEquals(stream, direct(encodeReplyBody("abc", body)).voiceOpusBytes())
        assertContentEquals(stream, stadium(body).voiceOpusBytes())
        assertEquals(300_000, stadium(body).voiceDurationMs())
    }

    @Test
    fun anOversizedVoiceMessageIsRefused() {
        val body = encodeVoiceBody(ByteArray(MAX_ATTACHMENT_BYTES), 1_000)
        assertNull(direct(body).voiceOpusBytes())
        assertNull(direct(body).voiceDurationMs())
        assertNull(stadium(body).voiceOpusBytes())
        assertNull(stadium(body).voiceDurationMs())
    }

    @Test
    fun aVoiceMessageWithoutAHeaderIsRefused() {
        assertNull(direct(VOICE_BODY_PREFIX + "AAA=").voiceOpusBytes())
        assertNull(direct(VOICE_BODY_PREFIX + "AAA=").voiceDurationMs())
        assertNull(stadium(VOICE_BODY_PREFIX + "not base64").voiceOpusBytes())
    }
}

package dev.stade.message

import dev.stade.audio.MIN_VOICE_DURATION_MS
import dev.stade.contact.Contact
import dev.stade.contact.PROMOTE_TO_CONTACT_PREFIX
import dev.stade.group.GRP_RXN_PREFIX
import dev.stade.identity.LocalIdentity
import dev.stade.stadium.STD_ABOUT_PREFIX
import dev.stade.stadium.STD_COUNT_PREFIX
import dev.stade.stadium.STD_COUNT_REQUEST_PREFIX
import dev.stade.stadium.STD_DELETE_PREFIX
import dev.stade.stadium.STD_INV_PREFIX
import dev.stade.stadium.STD_JOIN_PREFIX
import dev.stade.stadium.STD_LEAVE_PREFIX
import dev.stade.stadium.STD_MSG_DELETE_PREFIX
import dev.stade.stadium.STD_MSG_PREFIX
import dev.stade.stadium.STD_WELCOME_PREFIX
import dev.stade.sync.SyncEngine
import dev.stade.vanish.VanishManager
import dev.stade.vanish.VanishSessionInfo
import kotlinx.datetime.Clock

private const val TYPED_TEXT_MARK = "\u200B"

private val reservedPrefixes = RETIRED_BODY_PREFIXES + listOf(
    "\u0002", PROMOTE_TO_CONTACT_PREFIX, REPLY_BODY_PREFIX,
    IMAGE_BODY_PREFIX, VOICE_BODY_PREFIX, VIDEO_BODY_PREFIX, STICKER_BODY_PREFIX,
    REACTION_BODY_PREFIX, AVATAR_BODY_PREFIX, PROFILE_BODY_PREFIX, TYPING_BODY_PREFIX,
    VANISH_START_PREFIX, VANISH_CANCEL_PREFIX, VANISH_TAG_PREFIX,
    GRP_RXN_PREFIX, STD_MSG_PREFIX, STD_JOIN_PREFIX, STD_WELCOME_PREFIX, STD_LEAVE_PREFIX,
    STD_DELETE_PREFIX, STD_MSG_DELETE_PREFIX,
    STD_INV_PREFIX, STD_COUNT_PREFIX, STD_COUNT_REQUEST_PREFIX, STD_ABOUT_PREFIX
)

private fun looksReserved(text: String): Boolean = reservedPrefixes.any(text::startsWith)

internal fun asTypedText(text: String): String = if (looksReserved(text)) TYPED_TEXT_MARK + text else text

internal fun withoutTypedTextMark(text: String): String =
    text.removePrefix(TYPED_TEXT_MARK).takeIf(::looksReserved) ?: text

data class SendResult(val message: Message, val queued: Boolean)

class ChatService(
    private val messages: MessageManager,
    private val sync: SyncEngine,
    private val vanish: VanishManager,
    private val typingSignalEnabled: () -> Boolean = { true }
) {
    suspend fun send(owner: LocalIdentity, contact: Contact, text: String, replyToId: String? = null): Message =
        sendDetailed(owner, contact, asTypedText(text), replyToId).message

    suspend fun sendDetailed(
        owner: LocalIdentity,
        contact: Contact,
        body: String,
        replyToId: String? = null,
        messageId: String = messages.newId()
    ): SendResult =
        vanish.withLock(contact.id) {
            val session = vanish.currentSessionLocked(contact.id)
            val wireBody = if (replyToId != null) encodeReplyBody(replyToId, body) else body
            val now = Clock.System.now().toEpochMilliseconds()
            val msg = messages.saveOutgoing(contact.id, wireBody, now, session?.sessionId, messageId)
            val sentBody = if (session != null) {
                encodeVanishTag(session.sessionId, session.deadlineAtMs, wireBody)
            } else wireBody
            val queued = runCatching {
                sync.queueOutgoing(owner, contact, msg.id, sentBody, msg.timestamp)
            }.getOrDefault(false)
            SendResult(msg, queued)
        }

    fun isHandedOver(messageId: String): Boolean = messages.isHandedOver(messageId)

    fun discardUnsent(messageId: String) {
        messages.deleteMessages(listOf(messageId))
    }


    suspend fun sendImage(owner: LocalIdentity, contact: Contact, imageBytes: ByteArray, replyToId: String? = null, caption: String = ""): Message {
        val body = encodeImageBody(imageBytes, caption)
        return sendDetailed(owner, contact, body, replyToId).message
    }

    suspend fun sendVoice(owner: LocalIdentity, contact: Contact, opusBytes: ByteArray, durationMs: Int, replyToId: String? = null): Message {
        require(durationMs >= MIN_VOICE_DURATION_MS && opusBytes.isNotEmpty()) { "voice clip too short" }
        val body = encodeVoiceBody(opusBytes, durationMs)
        return sendDetailed(owner, contact, body, replyToId).message
    }

    suspend fun sendVideo(owner: LocalIdentity, contact: Contact, videoBytes: ByteArray, replyToId: String? = null, caption: String = ""): Message {
        val body = encodeVideoBody(videoBytes, caption)
        return sendDetailed(owner, contact, body, replyToId).message
    }


    suspend fun sendSticker(owner: LocalIdentity, contact: Contact, stickerBytes: ByteArray, replyToId: String? = null): Message {
        val body = encodeStickerBody(stickerBytes)
        return sendDetailed(owner, contact, body, replyToId).message
    }

    suspend fun sendReaction(owner: LocalIdentity, contact: Contact, targetMessageId: String, add: Boolean, emoji: String) {
        val body = encodeReactionBody(targetMessageId, add, emoji)
        val now = Clock.System.now().toEpochMilliseconds()
        runCatching {
            sync.queueOutgoing(owner, contact, messages.newId(), body, now)
        }
    }

    suspend fun sendTyping(owner: LocalIdentity, contact: Contact, typing: Boolean) {
        if (contact.kind != 0) return
        if (!typingSignalEnabled()) return
        if (!sync.isConnected(contact.id)) return
        val now = Clock.System.now().toEpochMilliseconds()
        runCatching {
            sync.queueOutgoing(owner, contact, messages.newId(), encodeTypingBody(typing), now)
        }
    }

    suspend fun startVanishMode(owner: LocalIdentity, contact: Contact, durationMs: Long): VanishSessionInfo =
        vanish.withLock(contact.id) {
            val now = Clock.System.now().toEpochMilliseconds()
            val session = vanish.startSessionLocked(contact.id, durationMs, now)
            runCatching {
                val body = encodeVanishStartBody(session.sessionId, session.startedAt, session.durationMs)
                sync.queueOutgoing(owner, contact, messages.newId(), body, now)
            }
            session
        }

    suspend fun cancelVanishMode(owner: LocalIdentity, contact: Contact): VanishSessionInfo? =
        vanish.withLock(contact.id) {
            val session = vanish.cancelCurrentSessionLocked(contact.id) ?: return@withLock null
            val now = Clock.System.now().toEpochMilliseconds()
            runCatching {
                sync.queueOutgoing(owner, contact, messages.newId(), encodeVanishCancelBody(session.sessionId), now)
            }
            session
        }
}

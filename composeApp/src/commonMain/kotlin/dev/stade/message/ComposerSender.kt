package dev.stade.message

import dev.stade.contact.ContactManager
import dev.stade.crypto.CryptoApi
import dev.stade.crypto.Encoding
import dev.stade.db.StadeDb
import dev.stade.group.GroupChatService
import dev.stade.identity.LocalIdentity
import dev.stade.stadium.StadiumChatService
import dev.stade.stadium.StadiumManager
import dev.stade.vanish.VanishManager
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.datetime.Clock
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

private const val PART_KEY_PREFIX = "send.part."

enum class PartKind { TEXT, IMAGE, VIDEO, VOICE }

class ComposerParts(
    val text: String,
    val replyToId: String? = null,
    val images: List<ByteArray> = emptyList(),
    val video: ByteArray? = null,
    val voice: ByteArray? = null,
    val voiceDurationMs: Int = 0
) {
    internal fun bodies(): Sequence<Pair<PartKind, String>> = sequence {
        if (images.isEmpty() && video == null && text.isNotEmpty()) yield(PartKind.TEXT to text)
        images.forEachIndexed { index, image -> yield(PartKind.IMAGE to encodeImageBody(image, if (index == 0) text else "")) }
        if (video != null) yield(PartKind.VIDEO to encodeVideoBody(video, if (images.isEmpty()) text else ""))
        if (voice != null) yield(PartKind.VOICE to encodeVoiceBody(voice, voiceDurationMs))
    }
}

class ComposerOutcome(val stored: Boolean, val failed: List<PartKind> = emptyList(), val reason: String = "")

@Serializable
private data class PartHeader(
    val ownerId: String,
    val scope: DraftScope,
    val conversationId: String,
    val messageId: String,
    val kind: PartKind,
    val replyToId: String? = null,
    val vanishSessionId: String? = null
)

class ComposerSender(
    private val db: StadeDb,
    private val crypto: CryptoApi,
    private val work: CoroutineScope,
    private val chat: ChatService,
    private val groupChat: GroupChatService,
    private val stadiumChat: StadiumChatService,
    private val contacts: ContactManager,
    private val stadiums: StadiumManager,
    private val scheduled: ScheduledMessageManager,
    private val vanish: VanishManager,
    private val drafts: OpenDrafts
) {
    private val delivery = Mutex()

    suspend fun send(owner: LocalIdentity, scope: DraftScope, conversationId: String, parts: ComposerParts): ComposerOutcome {
        val sending = drafts.sending(scope, conversationId, parts.text)
        return work.async {
            try {
                store(owner, scope, conversationId, parts, sending)
            } catch (failure: Throwable) {
                drafts.settled(sending)
                currentCoroutineContext().ensureActive()
                return@async ComposerOutcome(false, reason = failure.message.orEmpty())
            }
            ComposerOutcome(true, deliver(owner))
        }.await()
    }

    suspend fun resume(owner: LocalIdentity) {
        deliver(owner)
    }

    suspend fun schedule(contactId: String, text: String, replyToId: String?, scheduledAt: Long): Boolean {
        val sending = drafts.sending(DraftScope.DIRECT, contactId, text)
        return work.async {
            runCatching {
                db.transaction {
                    forgetDraft(db, DraftScope.DIRECT, contactId)
                    scheduled.schedule(contactId, text, replyToId, scheduledAt, Clock.System.now().toEpochMilliseconds())
                    drafts.settled(sending)
                }
            }.onFailure { drafts.settled(sending) }.isSuccess
        }.await()
    }

    private fun store(owner: LocalIdentity, scope: DraftScope, conversationId: String, parts: ComposerParts, sending: OpenDrafts.Sending) {
        val stamp = Clock.System.now().toEpochMilliseconds().toString().padStart(13, '0')
        db.transaction {
            forgetDraft(db, scope, conversationId)
            val session = if (scope == DraftScope.DIRECT) vanish.currentSessionLocked(conversationId)?.sessionId else null
            parts.bodies().forEachIndexed { index, (kind, body) ->
                val header = PartHeader(
                    owner.id, scope, conversationId, Encoding.toHex(crypto.randomBytes(16)), kind, parts.replyToId, session
                )
                db.stadeDbQueries.putKv(
                    PART_KEY_PREFIX + stamp + "." + index.toString().padStart(4, '0') + "." + header.messageId,
                    (Json.encodeToString(PartHeader.serializer(), header) + "\n" + body).encodeToByteArray()
                )
            }
            drafts.settled(sending)
        }
    }

    private suspend fun deliver(owner: LocalIdentity): List<PartKind> = delivery.withLock {
        val failed = mutableListOf<PartKind>()
        try {
            for (key in db.stadeDbQueries.selectKvKeysPrefixed("$PART_KEY_PREFIX%").executeAsList()) {
                val stored = db.stadeDbQueries.getKv(key).executeAsOneOrNull()?.decodeToString() ?: continue
                val header = runCatching {
                    Json.decodeFromString(PartHeader.serializer(), stored.substringBefore('\n'))
                }.getOrNull()
                if (header != null) {
                    if (header.ownerId != owner.id) continue
                    val sent = try {
                        hand(owner, header, stored.substringAfter('\n'))
                    } catch (closed: CancellationException) {
                        throw closed
                    } catch (_: Throwable) {
                        false
                    }
                    if (!sent) failed += header.kind
                }
                db.stadeDbQueries.deleteKv(key)
            }
        } catch (_: CancellationException) {
            currentCoroutineContext().ensureActive()
        }
        failed
    }

    private suspend fun hand(owner: LocalIdentity, part: PartHeader, content: String): Boolean {
        val body = if (part.kind == PartKind.TEXT) asTypedText(content) else content
        return when (part.scope) {
            DraftScope.DIRECT -> {
                val contact = contacts.get(part.conversationId)?.takeIf { it.ownerId == owner.id && it.kind != 2 }
                val stillVanishing = part.vanishSessionId == null ||
                    vanish.currentSessionLocked(part.conversationId)?.sessionId == part.vanishSessionId
                if (contact != null && stillVanishing && !chat.isHandedOver(part.messageId)) {
                    chat.discardUnsent(part.messageId)
                    chat.sendDetailed(owner, contact, body, part.replyToId, part.messageId)
                }
                true
            }
            DraftScope.GROUP -> groupChat.sendBody(owner, part.conversationId, body, part.replyToId, part.messageId)
            DraftScope.STADIUM -> stadiums.getStadium(part.conversationId)
                ?.let { stadiumChat.postBody(owner, it, body, part.messageId) } ?: false
        }
    }
}

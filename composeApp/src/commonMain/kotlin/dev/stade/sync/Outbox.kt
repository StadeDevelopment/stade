package dev.stade.sync

import dev.stade.crypto.CryptoApi
import dev.stade.crypto.Encoding
import dev.stade.db.StadeDb
import kotlinx.datetime.Clock

data class OutboxItem(
    val id: String,
    val contactId: String,
    val messageId: String,
    val payload: ByteArray,
    val attempts: Int,
    val createdAt: Long
)

enum class FollowUpKind(val wire: String) {
    REPLY("reply"),
    ROSTER("roster"),
    RELAY("relay"),
    RECEIPT("receipt");

    companion object {
        fun of(value: String): FollowUpKind? = entries.firstOrNull { it.wire == value }
    }
}

data class PendingFollowUpItem(
    val id: String,
    val kind: FollowUpKind?,
    val sourceContactId: String,
    val envelopeId: String,
    val targetContactId: String,
    val groupId: String?,
    val messageId: String,
    val timestamp: Long,
    val body: String
)

class Outbox(private val db: StadeDb, private val crypto: CryptoApi) {

    fun recordFollowUp(
        ownerId: String,
        kind: FollowUpKind,
        sourceContactId: String,
        envelopeId: String,
        targetContactId: String,
        groupId: String?,
        messageId: String,
        timestamp: Long,
        body: String
    ) {
        db.stadeDbQueries.insertPendingFollowUp(
            Encoding.toHex(crypto.randomBytes(16)), ownerId, kind.wire, sourceContactId, envelopeId,
            targetContactId, groupId, messageId, timestamp, body.encodeToByteArray(),
            Clock.System.now().toEpochMilliseconds()
        )
    }

    fun pendingFollowUps(ownerId: String): List<PendingFollowUpItem> =
        db.stadeDbQueries.selectPendingFollowUps(ownerId).executeAsList().map {
            PendingFollowUpItem(
                it.id, FollowUpKind.of(it.kind), it.sourceContactId, it.envelopeId, it.targetContactId,
                it.groupId, it.messageId, it.timestamp, it.body.decodeToString()
            )
        }

    fun discardFollowUp(id: String) {
        db.stadeDbQueries.deletePendingFollowUp(id)
    }

    fun holdsMessage(contactId: String, messageId: String): Boolean =
        db.stadeDbQueries.outboxHoldsMessage(contactId, messageId).executeAsOne() > 0L

    fun enqueueFollowUp(followUpId: String, contactId: String, messageId: String, payload: ByteArray) {
        val now = Clock.System.now().toEpochMilliseconds()
        db.transaction {
            db.stadeDbQueries.enqueueOutbox(Encoding.toHex(crypto.randomBytes(16)), contactId, messageId, payload, 0, now)
            db.stadeDbQueries.deletePendingFollowUp(followUpId)
        }
    }

    fun enqueue(contactId: String, messageId: String, payload: ByteArray): OutboxItem {
        val id = Encoding.toHex(crypto.randomBytes(16))
        val now = Clock.System.now().toEpochMilliseconds()
        db.stadeDbQueries.enqueueOutbox(id, contactId, messageId, payload, 0, now)
        return OutboxItem(id, contactId, messageId, payload, 0, now)
    }

    fun pendingIds(contactId: String): List<String> =
        db.stadeDbQueries.selectOutboxIds(contactId).executeAsList()

    fun item(id: String): OutboxItem? =
        db.stadeDbQueries.selectOutboxItem(id).executeAsOneOrNull()?.let {
            OutboxItem(it.id, it.contactId, it.messageId, it.payload, it.attempts.toInt(), it.createdAt)
        }

    fun bump(id: String) { db.stadeDbQueries.bumpOutbox(id) }
    fun remove(id: String) { db.stadeDbQueries.deleteOutbox(id) }
    fun removeForMessage(messageId: String, contactId: String) { db.stadeDbQueries.deleteOutboxForContactMessage(messageId, contactId) }
}

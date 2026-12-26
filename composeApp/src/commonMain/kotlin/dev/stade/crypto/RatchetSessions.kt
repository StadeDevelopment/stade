package dev.stade.crypto

import dev.stade.contact.Contact
import dev.stade.contact.ContactManager
import dev.stade.identity.LocalIdentity
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.Json

private val AD_PREFIX = "stade-ad-v2".encodeToByteArray()

private fun longBytes(value: Long): ByteArray {
    val out = ByteArray(8)
    for (i in 0 until 8) {
        out[i] = ((value ushr (56 - 8 * i)) and 0xff).toByte()
    }
    return out
}

private fun orderedPair(a: ByteArray, b: ByteArray): ByteArray {
    val n = minOf(a.size, b.size)
    for (i in 0 until n) {
        val x = a[i].toInt() and 0xff
        val y = b[i].toInt() and 0xff
        if (x != y) return if (x < y) a + b else b + a
    }
    return if (a.size <= b.size) a + b else b + a
}

fun envelopeAssociatedData(
    a: ByteArray,
    b: ByteArray,
    messageId: String,
    timestamp: Long,
    hash: (ByteArray) -> ByteArray
): ByteArray = hash(AD_PREFIX + orderedPair(a, b) + messageId.encodeToByteArray() + longBytes(timestamp))

class RatchetSessions(
    private val crypto: CryptoApi,
    private val pq: PqCrypto,
    private val contacts: ContactManager
) {
    private val ratchet = DoubleRatchet(crypto, pq)
    private val states = mutableMapOf<String, DoubleRatchet.State>()
    private val locks = mutableMapOf<String, Mutex>()
    private val locksMutex = Mutex()
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }

    private suspend fun lockFor(contactId: String): Mutex =
        locksMutex.withLock { locks.getOrPut(contactId) { Mutex() } }

    private fun initialState(owner: LocalIdentity, contact: Contact): DoubleRatchet.State =
        ratchet.initSymmetric(
            rootSeed = contact.rootKey,
            ownDh = KeyPair(owner.publicHandshakeKey, owner.privateHandshakeKey),
            peerDhPub = contact.publicHandshakeKey,
            isAlice = contact.isAlice,
            ownKem = KeyPair(owner.publicMlKemKey, owner.privateMlKemKey),
            peerKemPub = contact.publicMlKemKey
        )

    private fun encodeState(state: DoubleRatchet.State): ByteArray =
        json.encodeToString(RatchetSnapshot.serializer(), RatchetSerializer.toSnapshot(state)).encodeToByteArray()

    internal fun propose(owner: LocalIdentity, contact: Contact): ProposedSession = ProposedSession(owner, contact)

    internal inner class ProposedSession(private val owner: LocalIdentity, private val contact: Contact) {
        private val state = initialState(owner, contact)

        fun snapshot(): ByteArray = encodeState(state)

        fun seal(plaintext: ByteArray, messageId: String, timestamp: Long): ByteArray =
            ratchet.encrypt(state, plaintext, associatedData(messageId, timestamp))

        fun canOpen(frame: ByteArray, messageId: String, timestamp: Long): Boolean {
            val trial = RatchetSerializer.fromSnapshot(RatchetSerializer.toSnapshot(state))
            return runCatching { ratchet.decrypt(trial, frame, associatedData(messageId, timestamp)) }.getOrNull() != null
        }

        private fun associatedData(messageId: String, timestamp: Long): ByteArray =
            symmetricAd(owner.publicSigningKey, contact.publicSigningKey, messageId, timestamp)
    }

    private fun loadOrInit(owner: LocalIdentity, contact: Contact): DoubleRatchet.State {
        states[contact.id]?.let { return it }
        val saved = contact.ratchetState
        val state = if (saved != null) {
            val text = saved.decodeToString()
            val snap = runCatching { json.decodeFromString(RatchetSnapshot.serializer(), text) }
                .getOrElse { json.decodeFromString(LegacyRatchetSnapshot.serializer(), text).toCurrent() }
            val loaded = RatchetSerializer.fromSnapshot(snap)
            if (loaded.sendChainKey == null || loaded.recvChainKey == null || loaded.dhRecvPub == null) {
                initialState(owner, contact)
            } else {
                if (contact.isAlice && ratchet.hasNeverRatcheted(loaded, owner.publicHandshakeKey)) {
                    ratchet.startSendRatchet(loaded)
                }
                loaded
            }
        } else {
            initialState(owner, contact)
        }
        states[contact.id] = state
        return state
    }

    private fun persist(contactId: String, state: DoubleRatchet.State) {
        contacts.saveRatchet(contactId, encodeState(state))
    }

    suspend fun seal(
        owner: LocalIdentity,
        contact: Contact,
        plaintext: ByteArray,
        messageId: String,
        timestamp: Long
    ): ByteArray =
        lockFor(contact.id).withLock {
            val fresh = contacts.get(contact.id) ?: contact
            val state = loadOrInit(owner, fresh)
            val ad = symmetricAd(owner.publicSigningKey, fresh.publicSigningKey, messageId, timestamp)
            val out = ratchet.encrypt(state, plaintext, ad)
            persist(contact.id, state)
            out
        }

    suspend fun sealIfFits(
        owner: LocalIdentity,
        contact: Contact,
        plaintext: ByteArray,
        messageId: String,
        timestamp: Long,
        held: () -> Boolean = { false },
        fits: (ByteArray) -> Boolean
    ): ByteArray? =
        lockFor(contact.id).withLock {
            if (held()) return@withLock null
            val fresh = contacts.get(contact.id) ?: contact
            val state = loadOrInit(owner, fresh)
            val rollback = RatchetSerializer.toSnapshot(state)
            val ad = symmetricAd(owner.publicSigningKey, fresh.publicSigningKey, messageId, timestamp)
            val out = ratchet.encrypt(state, plaintext, ad)
            if (!fits(out)) {
                states[contact.id] = RatchetSerializer.fromSnapshot(rollback)
                return@withLock null
            }
            persist(contact.id, state)
            out
        }

    suspend fun open(
        owner: LocalIdentity,
        contact: Contact,
        frame: ByteArray,
        messageId: String,
        timestamp: Long
    ): ByteArray? = open(owner, contact, frame, messageId, timestamp) { it }

    suspend fun <T> open(
        owner: LocalIdentity,
        contact: Contact,
        frame: ByteArray,
        messageId: String,
        timestamp: Long,
        commit: (ByteArray) -> T
    ): T? =
        lockFor(contact.id).withLock {
            val fresh = contacts.get(contact.id) ?: contact
            val state = loadOrInit(owner, fresh)
            val ad = symmetricAd(owner.publicSigningKey, fresh.publicSigningKey, messageId, timestamp)
            val out = ratchet.decrypt(state, frame, ad) ?: return@withLock null
            try {
                contacts.inTransaction {
                    persist(contact.id, state)
                    commit(out)
                }
            } catch (failure: Throwable) {
                states.remove(contact.id)
                throw failure
            }
        }

    private fun symmetricAd(
        a: ByteArray,
        b: ByteArray,
        messageId: String,
        timestamp: Long
    ): ByteArray = envelopeAssociatedData(a, b, messageId, timestamp, crypto::hash)

    private fun compareLex(a: ByteArray, b: ByteArray): Int {
        val n = minOf(a.size, b.size)
        for (i in 0 until n) {
            val x = a[i].toInt() and 0xff
            val y = b[i].toInt() and 0xff
            if (x != y) return x - y
        }
        return a.size - b.size
    }

    internal suspend fun <T> withContactLock(contactId: String, block: () -> T): T =
        lockFor(contactId).withLock { block() }

    internal suspend fun replaceContact(
        contactId: String,
        update: suspend () -> Contact
    ): Contact = lockFor(contactId).withLock {
        try {
            update()
        } finally {
            states.remove(contactId)
        }
    }

    suspend fun forget(contactId: String) {
        locksMutex.withLock {
            states.remove(contactId)
            locks.remove(contactId)
        }
    }
}

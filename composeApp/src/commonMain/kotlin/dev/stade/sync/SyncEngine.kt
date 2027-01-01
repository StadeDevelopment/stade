package dev.stade.sync

import dev.stade.reportBackgroundFailure
import dev.stade.runCancellable
import dev.stade.transport.LinkNegotiationFailed
import dev.stade.transport.handshakeLinkBinding
import dev.stade.contact.Contact
import dev.stade.contact.ContactManager
import dev.stade.contact.HandshakeEphemeral
import dev.stade.contact.HandshakeService
import dev.stade.contact.InvitePayload
import dev.stade.contact.PROMOTE_TO_CONTACT_PREFIX
import dev.stade.contact.PeerEphemeral
import dev.stade.crypto.CryptoApi
import dev.stade.crypto.Encoding
import dev.stade.crypto.PqCrypto
import dev.stade.crypto.RatchetSessions
import dev.stade.group.GRP_ACT_KICK
import dev.stade.group.GRP_ACT_LEAVE
import dev.stade.group.GRP_ACT_REACTION
import dev.stade.group.GRP_ACT_RECEIPT
import dev.stade.group.GRP_FRAME_PREFIX
import dev.stade.group.GRP_INV_PREFIX
import dev.stade.group.GRP_JOIN_PREFIX
import dev.stade.group.GRP_KICK_PREFIX
import dev.stade.group.GRP_LEAVE_PREFIX
import dev.stade.group.GRP_MSG_PREFIX
import dev.stade.group.GRP_ROSTER_PREFIX
import dev.stade.group.GRP_RXN_PREFIX
import dev.stade.group.GRP_WELCOME_PREFIX
import dev.stade.group.GROUP_PROTOCOL_VERSION
import dev.stade.group.GroupFrame
import dev.stade.group.GroupManager
import dev.stade.group.GroupMemberEntry
import dev.stade.identity.LocalIdentity
import dev.stade.identity.StadeId
import dev.stade.identity.sanitizeDisplayName
import dev.stade.message.AVATAR_BODY_PREFIX
import dev.stade.message.MAX_BIO_LEN
import dev.stade.message.MessageManager
import dev.stade.message.PROFILE_BODY_PREFIX
import dev.stade.message.REACTION_BODY_PREFIX
import dev.stade.message.TYPING_BODY_PREFIX
import dev.stade.message.VANISH_CANCEL_PREFIX
import dev.stade.message.VANISH_START_PREFIX
import dev.stade.message.encodeTypingBody
import dev.stade.message.parseAvatarBody
import dev.stade.message.parseProfileBody
import dev.stade.message.parseReactionWrapper
import dev.stade.message.parseTypingBody
import dev.stade.message.parseVanishCancelBody
import dev.stade.message.parseVanishStartBody
import dev.stade.message.parseVanishTag
import dev.stade.stadium.STD_ABOUT_PREFIX
import dev.stade.stadium.STD_COUNT_PREFIX
import dev.stade.stadium.STD_COUNT_REQUEST_PREFIX
import dev.stade.stadium.STD_DELETE_PREFIX
import dev.stade.stadium.STD_INV_PREFIX
import dev.stade.stadium.STD_MSG_DELETE_PREFIX
import dev.stade.stadium.STD_JOIN_PREFIX
import dev.stade.stadium.STD_LEAVE_PREFIX
import dev.stade.stadium.STD_MSG_PREFIX
import dev.stade.stadium.STD_WELCOME_PREFIX
import dev.stade.stadium.StadiumManager
import dev.stade.transport.Connection
import dev.stade.ui.i18n.I18n
import dev.stade.vanish.VanishManager
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.datetime.Clock
import kotlinx.serialization.json.Json

private const val HANDSHAKE_STEP_MS = 45_000L
private const val UNVERIFIED_ATTEMPT_MS = 3_000L
private const val ATTEMPT_POLL_MS = 50L
private const val UNPROVEN_SERIAL = 0L
private const val PING_INTERVAL_MS = 20_000L
private const val WATCHDOG_TICK_MS = 10_000L
private const val RECEIVE_ATTEMPTS = 4
private const val RECEIVE_RETRY_MS = 200L
private const val SILENCE_LIMIT_MS = 60_000L
internal const val STALE_SESSION_MS = 40_000L

private val NO_FOLLOW_UP: suspend () -> Unit = {}

private val ALREADY_PROCESSED: suspend () -> Unit = {}

private fun followUp(action: suspend () -> Unit): suspend () -> Unit = action

private class EnvelopeDeferred : RuntimeException()

private inline fun <T> bestEffort(fallback: T, block: () -> T): T =
    try {
        block()
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        fallback
    }

class SyncEngine(
    private val crypto: CryptoApi,
    private val pq: PqCrypto,
    private val contacts: ContactManager,
    private val messages: MessageManager,
    private val ratchet: RatchetSessions,
    private val outbox: Outbox,
    private val handshakeService: HandshakeService,
    private val vanish: VanishManager,
    val groupManager: GroupManager? = null,
    val stadiumManager: StadiumManager? = null,
    private val nowMs: () -> Long = { Clock.System.now().toEpochMilliseconds() }
) {
    private val protocolVersion = 5
    private val json = Json { ignoreUnknownKeys = true }
    private val _events = MutableSharedFlow<SyncEvent>(extraBufferCapacity = 64)
    val events: SharedFlow<SyncEvent> = _events
    private val sessions = mutableMapOf<String, ContactSession>()
    private val sessionsLock = Mutex()
    @Volatile private var latestSessionSerial = 0L
    private val negotiating = mutableSetOf<Job>()
    @Volatile private var retired = false
    @Volatile private var accepting = true

    internal fun retire() {
        retired = true
        accepting = false
        abandonHandshakes()
        if (sessionsLock.tryLock()) {
            try {
                sessions.keys.toList().forEach { retireLocked(it) }
            } finally {
                sessionsLock.unlock()
            }
        }
    }

    private suspend fun sendActive(connection: Connection, frame: ByteArray) {
        if (retired) throw kotlinx.coroutines.CancellationException("Session closed")
        connection.send(frame)
    }
    private val _connected = MutableStateFlow<Set<String>>(emptySet())
    val connectedContacts: StateFlow<Set<String>> = _connected.asStateFlow()
    private val _versionMismatch = MutableStateFlow<VersionMismatch?>(null)
    val peerVersionMismatch: StateFlow<VersionMismatch?> = _versionMismatch.asStateFlow()
    @Volatile var selfAddressesProvider: () -> List<String> = { emptyList() }
    @Volatile var expectedPeerProvider: (String) -> dev.stade.transport.ExpectedPeer? = { null }
    @Volatile var invitesOpenProvider: () -> Boolean = { false }
    @Volatile var stadiumAdmissionProvider: () -> Boolean = { false }
    @Volatile private var forgottenIds = emptySet<String>()
    @Volatile private var forgottenLoaded = false
    @Volatile private var pendingReAdds = emptySet<String>()
    private val negotiations = mutableMapOf<String, PeerNegotiation>()
    private val negotiationsLock = Mutex()
    private val keyAttempts = mutableMapOf<String, KeyAttempt>()
    private val unregisteredKeys = mutableMapOf<String, Connection>()

    data class VersionMismatch(val peerId: String, val peerIsNewer: Boolean)

    sealed interface SyncEvent {
        data class ContactConnected(val contactId: String, val isNew: Boolean) : SyncEvent
        data class ContactDisconnected(val contactId: String) : SyncEvent
        data class MessageReceived(val contactId: String, val messageId: String) : SyncEvent
        data class GroupMessageReceived(val groupId: String) : SyncEvent
        data class GroupInviteReceived(val groupId: String, val groupName: String) : SyncEvent
        data class GroupMemberRemoved(val groupId: String) : SyncEvent
        data class GroupRosterUpdated(val groupId: String) : SyncEvent
        data class RemovedFromGroup(val groupId: String, val groupName: String) : SyncEvent
        data class HandshakeRejected(val reason: String, val peerId: String? = null) : SyncEvent
        data class DecryptFailed(val contactId: String) : SyncEvent
        data class SendFailed(val contactId: String, val reason: String) : SyncEvent
        data class ReactionUpdated(val messageId: String) : SyncEvent
        data class AvatarUpdated(val contactId: String) : SyncEvent
        data class ProfileUpdated(val contactId: String) : SyncEvent
        data class TypingChanged(val contactId: String, val typing: Boolean) : SyncEvent
        data class StadiumMessageReceived(val stadiumId: String) : SyncEvent
        data class StadiumContactReleased(val contactId: String, val forget: Boolean) : SyncEvent
        data class StadiumDeleted(val stadiumId: String) : SyncEvent
        data class StadiumMessageDeleted(val stadiumId: String, val messageId: String) : SyncEvent
        data class StadiumInviteReceived(val code: String) : SyncEvent
    }

    suspend fun queueOutgoing(
        owner: LocalIdentity,
        contact: Contact,
        messageId: String,
        body: String,
        timestamp: Long
    ): Boolean = queueOutgoing(owner, contact, messageId, body, timestamp, settling = false)

    private suspend fun queueOutgoing(
        owner: LocalIdentity,
        contact: Contact,
        messageId: String,
        body: String,
        timestamp: Long,
        settling: Boolean
    ): Boolean {
        if (retired) return false
        var held = false
        var encoded: ByteArray? = null
        val sealed = try {
            ratchet.sealIfFits(
                owner, contact, body.encodeToByteArray(), messageId, timestamp,
                held = {
                    held = !settling && contacts.isUnproven(contact.id)
                    if (held) {
                        outbox.recordFollowUp(
                            owner.id, FollowUpKind.REPLY, contact.id, messageId, contact.id, null, messageId, timestamp, body
                        )
                    }
                    held
                }
            ) { candidate ->
                val frame = json.encodeToString(
                    MessagePayload.serializer(),
                    MessagePayload(messageId, timestamp, candidate)
                ).encodeToByteArray()
                encoded = frame
                frame.size <= FrameCodec.MAX_LEN
            }
        } catch (e: Throwable) {
            _events.tryEmit(SyncEvent.SendFailed(contact.id, e.message ?: e::class.simpleName ?: I18n.current.unknownError))
            return false
        }
        if (held) return true
        val frame = encoded
        if (sealed == null || frame == null) {
            _events.tryEmit(SyncEvent.SendFailed(contact.id, I18n.current.sendBodyTooLarge))
            return false
        }
        outbox.enqueue(contact.id, messageId, frame)
        sessionsLock.withLock { sessions[contact.id] }?.notifyOutbox()
        return true
    }

    private fun abandonHandshakes() {
        val abandoned = synchronized(negotiating) { negotiating.toList() }
        abandoned.forEach { it.cancel() }
    }

    private suspend fun negotiate(owner: LocalIdentity, connection: Connection, outbound: Boolean): Negotiated? {
        val attempt = KeyAttempt()
        try {
            return coroutineScope {
                val job = checkNotNull(coroutineContext[Job])
                synchronized(negotiating) { negotiating += job }
                try {
                    if (retired || !accepting) null else handshake(owner, connection, outbound, attempt)
                } finally {
                    synchronized(negotiating) { negotiating -= job }
                }
            }
        } catch (_: CancellationException) {
            currentCoroutineContext().ensureActive()
            return null
        } finally {
            withContext(NonCancellable) { negotiationsLock.withLock { keyAttempts.values.removeAll { it === attempt } } }
        }
    }

    suspend fun handleConnection(owner: LocalIdentity, connection: Connection, outbound: Boolean = false): Boolean =
        try {
            serve(owner, connection, outbound)
        } finally {
            withContext(NonCancellable) {
                sessionsLock.withLock { unregisteredKeys.values.removeAll { it === connection } }
                runCancellable { connection.close() }
            }
        }

    private suspend fun serve(owner: LocalIdentity, connection: Connection, outbound: Boolean): Boolean {
        var sessionStarted = false
        coroutineScope {
            val handshakeOutcome = try {
                negotiate(owner, connection, outbound)
            } catch (failure: LinkNegotiationFailed) {
                if (outbound) {
                    _events.tryEmit(SyncEvent.HandshakeRejected(failure.message.orEmpty()))
                }
                return@coroutineScope
            }
            if (handshakeOutcome == null) return@coroutineScope
            val contact = handshakeOutcome.contact
            val isNew = handshakeOutcome.isNew
            val peerWireProtocol = handshakeOutcome.peerWireProtocol
            val preferOutbound = owner.stadeId < contact.id
            val session = ContactSession(
                this@coroutineScope, owner, contact, connection, peerWireProtocol, isNew, handshakeOutcome.earlyRecord
            )
            val replaced = sessionsLock.withLock {
                ensureActive()
                if (retired || !accepting) return@withLock null
                unregisteredKeys.values.removeAll { it === connection }
                if (isNew && contacts.get(contact.id)?.rootKey?.contentEquals(contact.rootKey) != true) return@withLock null
                clearVersionMismatchFor(contact.id)
                contacts.markSeen(contact.id, Clock.System.now().toEpochMilliseconds())
                val existing = sessions[contact.id]
                val existingHealthy = existing != null && existing.isAlive() && !existing.isStale()
                if (outbound != preferOutbound && existingHealthy && !isNew) return@withLock null
                latestSessionSerial += 1
                session.provenSerial = if (contacts.isUnproven(contact.id)) UNPROVEN_SERIAL else latestSessionSerial
                sessions[contact.id] = session
                _connected.value = sessions.keys.toSet()
                listOfNotNull(existing)
            }
            if (replaced == null) return@coroutineScope
            replaced.forEach { runCatching { it.cancelAndJoin() } }
            val stillOwner = sessionsLock.withLock { !retired && accepting && sessions[contact.id] === session }
            if (!stillOwner) {
                session.cancel()
                return@coroutineScope
            }
            _events.tryEmit(SyncEvent.ContactConnected(contact.id, isNew))
            sessionStarted = true
            try {
                session.run()
            } finally {
                val endedAsOwner = withContext(NonCancellable) {
                    sessionsLock.withLock {
                        val owner = sessions[contact.id] === session
                        if (owner) {
                            sessions.remove(contact.id)
                            _connected.value = sessions.keys.toSet()
                        }
                        owner
                    }
                }
                if (endedAsOwner) _events.tryEmit(SyncEvent.ContactDisconnected(contact.id))
            }
        }
        return sessionStarted
    }

    private class Negotiated(
        val contact: Contact,
        val isNew: Boolean,
        val peerWireProtocol: Int,
        val earlyRecord: SyncRecord? = null
    )

    private class Established(val contact: Contact, val isNew: Boolean, val earlyRecord: SyncRecord? = null)

    private suspend fun handshake(
        owner: LocalIdentity,
        connection: Connection,
        outbound: Boolean,
        attempt: KeyAttempt
    ): Negotiated? {
        val sessionSerialAtStart = latestSessionSerial
        val ourNonce = crypto.randomBytes(32)
        val ourEphemeral = handshakeService.newEphemeral()
        val linkBinding = connection.handshakeLinkBinding()
        val linkContext = if (linkBinding == null) byteArrayOf()
            else "stade-lan-auth-v2".encodeToByteArray() + linkBinding
        val helloDraft = HelloPayload(
            protocolVersion = protocolVersion,
            stadeId = owner.stadeId,
            nickname = owner.nickname,
            signingPublicKey = owner.publicSigningKey,
            handshakePublicKey = owner.publicHandshakeKey,
            mlkemPublicKey = owner.publicMlKemKey,
            mldsaPublicKey = owner.publicMlDsaKey,
            nonce = ourNonce,
            transcriptCommitment = ByteArray(0),
            addresses = selfAddressesFor(connection.remoteAddress),
            reAddRequest = outbound && reAddsPeerAt(connection.remoteAddress),
            groupProtocol = GROUP_PROTOCOL_VERSION,
            wireProtocol = WIRE_PROTOCOL_VERSION,
            ephemeralHandshakeKey = ourEphemeral.dh.publicKey,
            ephemeralMlKemKey = ourEphemeral.kem.publicKey
        )
        var ourTc = transcriptCommitment(helloDraft)
        var ourHello = helloDraft.copy(transcriptCommitment = ourTc)
        suspend fun sendOurHello(): Boolean = withTimeoutOrNull(HANDSHAKE_STEP_MS) {
            runCancellable {
                sendActive(connection, FrameCodec.encode(SyncRecord(RecordType.HELLO, json.encodeToString(HelloPayload.serializer(), ourHello).encodeToByteArray())))
            }.onFailure { if (it is LinkNegotiationFailed) throw it }.isSuccess
        } == true
        if (outbound) {
            if (!sendOurHello()) return null
        } else if (retired || !accepting) {
            return null
        }

        val helloFrame = withTimeoutOrNull(45_000) { connection.receive() } ?: return null
        val helloRecord = FrameCodec.decode(helloFrame) ?: return null
        if (helloRecord.type != RecordType.HELLO) return null
        val peerHello = runCatching {
            json.decodeFromString(HelloPayload.serializer(), helloRecord.payload.decodeToString())
        }.getOrNull() ?: return null

        if (peerHello.protocolVersion != protocolVersion) {
            val peerIsNewer = peerHello.protocolVersion > protocolVersion
            val known = runCatching { contacts.findByStadeId(peerHello.stadeId) }.getOrNull()
            if (known == null || known.kind != 0 || known.ownerId != owner.id) return null
            if (!presentsStoredIdentity(peerHello, known)) return null
            _versionMismatch.value = VersionMismatch(peerHello.stadeId, peerIsNewer)
            if (!outbound && !retired && accepting) sendOurHello()
            _events.tryEmit(
                SyncEvent.HandshakeRejected(
                    if (peerIsNewer) I18n.current.updateRequiredByYou
                    else I18n.current.updateRequiredByPeer,
                    peerHello.stadeId
                )
            )
            return null
        }
        if (peerHello.signingPublicKey.size != 32 ||
            peerHello.handshakePublicKey.size != 32 ||
            peerHello.mlkemPublicKey.size != 1184 ||
            peerHello.mldsaPublicKey.size != 1952 ||
            peerHello.ephemeralHandshakeKey.size != 32 ||
            peerHello.ephemeralMlKemKey.size != 1184
        ) {
            _events.tryEmit(SyncEvent.HandshakeRejected(I18n.current.hsKeySizeBad, peerHello.stadeId))
            return null
        }
        if (peerHello.signingPublicKey.contentEquals(owner.publicSigningKey)) {
            _events.tryEmit(SyncEvent.HandshakeRejected(I18n.current.hsSelfConnected, peerHello.stadeId))
            return null
        }

        val derivedPeerId = StadeId.derive(peerHello.signingPublicKey, peerHello.mldsaPublicKey, crypto::hash)
        if (derivedPeerId != peerHello.stadeId) {
            _events.tryEmit(SyncEvent.HandshakeRejected(I18n.current.hsStadeIdMismatch, peerHello.stadeId))
            return null
        }
        if (!outbound && peerHello.stadeId in pendingReAdds) {
            ourHello = helloDraft.copy(reAddRequest = true)
            ourTc = transcriptCommitment(ourHello)
            ourHello = ourHello.copy(transcriptCommitment = ourTc)
        }
        val expected = runCatching { expectedPeerProvider(connection.remoteAddress) }.getOrNull()
        if (expected != null &&
            !expected.matches(peerHello.stadeId, peerHello.signingPublicKey, peerHello.mldsaPublicKey)
        ) {
            _events.tryEmit(
                SyncEvent.HandshakeRejected(I18n.current.hsInviteIdentityMismatch, peerHello.stadeId)
            )
            return null
        }
        val forgottenPeer = peerHello.stadeId in forgotten()
        if (forgottenPeer && !peerHello.reAddRequest) return null

        val peerEphemeral = PeerEphemeral(peerHello.ephemeralHandshakeKey, peerHello.ephemeralMlKemKey)
        val expectedPeerTc = transcriptCommitment(peerHello)
        if (!expectedPeerTc.contentEquals(peerHello.transcriptCommitment)) {
            _events.tryEmit(SyncEvent.HandshakeRejected(I18n.current.hsTranscriptMismatch, peerHello.stadeId))
            return null
        }

        val existingBeforeAuth = contacts.findByStadeId(peerHello.stadeId)
            ?: contacts.findByPublicKey(peerHello.signingPublicKey)

        if (existingBeforeAuth != null &&
            (!existingBeforeAuth.publicSigningKey.contentEquals(peerHello.signingPublicKey) ||
                !existingBeforeAuth.publicMlDsaKey.contentEquals(peerHello.mldsaPublicKey))
        ) {
            _events.tryEmit(
                SyncEvent.HandshakeRejected(I18n.current.hsIdentityKeyMismatch, peerHello.stadeId)
            )
            return null
        }

        if (!outbound) {
            if (retired || !accepting) return null
            val knownContact = existingBeforeAuth != null && existingBeforeAuth.ownerId == owner.id
            if (!knownContact && newContactAdmission(peerHello, expected != null) is NewContactAdmission.Refused) return null
            if (!sendOurHello()) return null
        }

        if (existingBeforeAuth == null && negotiationsLock.withLock { peerHello.stadeId in negotiations }) return null
        val peerOffers = peerHello.stadeId < owner.stadeId
        if (existingBeforeAuth == null && peerOffers && !reserveNewKeys(peerHello.stadeId, attempt)) return null

        val weAreStadiumJoining = stadiumManager?.getPendingJoinForContact(peerHello.stadeId) != null
        val authMessage = authSignatureMessage(
            peerHello.nonce, ourTc, peerHello.transcriptCommitment,
            weAreStadiumJoining, existingBeforeAuth == null
        ) + linkContext
        val ourEdSig = crypto.sign(owner.privateSigningKey, authMessage)
        val ourDsaSig = pq.signMlDsa(owner.privateMlDsaKey, owner.publicMlDsaKey, authMessage)
        val ourAuth = AuthPayload(
            owner.stadeId, ourEdSig, ourDsaSig,
            isStadiumJoin = weAreStadiumJoining,
            noExistingContact = existingBeforeAuth == null
        )
        val authSent = withTimeoutOrNull(HANDSHAKE_STEP_MS) {
            runCatching {
                sendActive(connection, FrameCodec.encode(SyncRecord(RecordType.AUTH, json.encodeToString(AuthPayload.serializer(), ourAuth).encodeToByteArray())))
            }.isSuccess
        }
        if (authSent != true) return null

        val authFrame = withTimeoutOrNull(45_000) { connection.receive() } ?: return null
        val authRecord = FrameCodec.decode(authFrame) ?: return null
        if (authRecord.type != RecordType.AUTH) return null
        val peerAuth = runCatching {
            json.decodeFromString(AuthPayload.serializer(), authRecord.payload.decodeToString())
        }.getOrNull() ?: return null
        if (retired || !accepting) return null
        if (peerAuth.stadeId != peerHello.stadeId) {
            _events.tryEmit(SyncEvent.HandshakeRejected(I18n.current.hsAuthStadeIdMismatch, peerHello.stadeId))
            return null
        }

        val peerAuthMessage = authSignatureMessage(
            ourNonce, peerHello.transcriptCommitment, ourTc,
            peerAuth.isStadiumJoin, peerAuth.noExistingContact
        ) + linkContext
        val edOk = crypto.verify(peerHello.signingPublicKey, peerAuthMessage, peerAuth.edSignature)
        val dsaOk = pq.verifyMlDsa(peerHello.mldsaPublicKey, peerAuthMessage, peerAuth.mldsaSignature)
        if (!edOk || !dsaOk) {
            _events.tryEmit(SyncEvent.HandshakeRejected(
                if (!edOk && !dsaOk) I18n.current.hsSignaturesInvalid
                else if (!edOk) I18n.current.hsEdInvalid
                else I18n.current.hsMldsaInvalid,
                peerHello.stadeId
            ))
            return null
        }
        attempt.verified = true

        val existing = existingBeforeAuth
        if (existing != null && !peerAuth.noExistingContact) {
            if (existing.ownerId != owner.id) return null
            if (peerHello.addresses.isNotEmpty()) {
                val nonLan = (existing.addresses + peerHello.addresses).filter { !it.startsWith("lan://") }
                val currentLan = peerHello.addresses.filter { it.startsWith("lan://") }
                val merged = (nonLan + currentLan).distinct()
                if (merged != existing.addresses) {
                    runCatching { contacts.setAddresses(existing.id, merged) }
                }
            }
            if (forgottenPeer) unforget(peerHello.stadeId)
            pendingReAdds = pendingReAdds - peerHello.stadeId
            noteGroupProtocol(existing.id, peerHello.groupProtocol)
            return Negotiated(existing, false, peerHello.wireProtocol)
        }

        if (existing != null && existing.ownerId != owner.id) return null

        val admission = newContactAdmission(peerHello, expected != null)
        val refused = admission is NewContactAdmission.Refused ||
            (admission == NewContactAdmission.StadiumOnly && !peerAuth.isStadiumJoin)
        val renewing = refused && existing != null && contacts.isUnproven(existing.id)
        if (admission is NewContactAdmission.Refused && !renewing) {
            _events.tryEmit(SyncEvent.HandshakeRejected(admission.reason, peerHello.stadeId))
            return null
        }
        if (refused && !renewing) {
            _events.tryEmit(SyncEvent.HandshakeRejected(I18n.current.hsNoOpenInvite, peerHello.stadeId))
            return null
        }
        val admittedAsSubscriber = peerAuth.isStadiumJoin && expected == null &&
            readInviteWindow(stadiumAdmissionProvider, ::reportBackgroundFailure) == InviteWindowStatus.Open
        if (forgottenPeer) unforget(peerHello.stadeId)

        val established = negotiatingWith(peerHello.stadeId) { commit ->
            performNewContactHandshake(
                owner, connection, peerHello, existing, ourEphemeral, peerEphemeral, admittedAsSubscriber,
                peerHoldsSession = !peerAuth.noExistingContact, sessionSerialAtStart = sessionSerialAtStart,
                renewing = renewing, prefersConnection = outbound == (owner.stadeId < peerHello.stadeId),
                attempt = attempt, commit = commit
            )
        }
        if (established == null) return null
        pendingReAdds = pendingReAdds - peerHello.stadeId
        noteGroupProtocol(established.contact.id, peerHello.groupProtocol)
        return Negotiated(established.contact, established.isNew, peerHello.wireProtocol, established.earlyRecord)
    }

    private fun reAddsPeerAt(address: String): Boolean {
        val expected = runCatching { expectedPeerProvider(address) }.getOrNull()
        if (expected != null) return expected.stadeId in pendingReAdds
        return pendingReAdds.any { address in contacts.get(it)?.addresses.orEmpty() }
    }

    private val rosterPushedAhead = mutableSetOf<String>()
    private val followUpDelivery = Mutex()

    @Volatile private var followUpsHeld = false

    suspend fun deliverFollowUps(owner: LocalIdentity) {
        if (retired) return
        followUpDelivery.withLock {
            val items = try {
                outbox.pendingFollowUps(owner.id)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Throwable) {
                followUpsHeld = true
                return
            }
            val held = mutableSetOf<String>()
            for (item in items) {
                if (retired) return
                if (item.targetContactId in held) continue
                try {
                    deliverFollowUp(owner, item)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Throwable) {
                    held += item.targetContactId
                }
            }
            followUpsHeld = held.isNotEmpty()
        }
    }

    private fun followUpTarget(owner: LocalIdentity, item: PendingFollowUpItem): Contact? {
        val kind = item.kind ?: return null
        val target = contacts.get(item.targetContactId)?.takeIf { it.ownerId == owner.id } ?: return null
        val groupId = item.groupId ?: return target.takeIf { kind == FollowUpKind.REPLY }
        val groups = groupManager ?: return null
        if (groups.getGroup(groupId)?.ownerId != owner.id) return null
        if (!groups.isMember(groupId, target.id)) return null
        if ((kind == FollowUpKind.RELAY || kind == FollowUpKind.RECEIPT) && target.groupProto < GROUP_PROTOCOL_VERSION) return null
        return target
    }

    private suspend fun settle(owner: LocalIdentity, contact: Contact): Boolean = followUpDelivery.withLock {
        fun waiting() = outbox.pendingFollowUps(owner.id).filter { it.targetContactId == contact.id }
        fun current() = contacts.get(contact.id)?.rootKey?.contentEquals(contact.rootKey) == true
        while (!retired && current()) {
            waiting().forEach { deliverFollowUp(owner, it, settling = true) }
            val settled = ratchet.withContactLock(contact.id) {
                (current() && waiting().isEmpty()).also { if (it) contacts.markProven(contact.id) }
            }
            if (settled) return@withLock true
        }
        false
    }

    private suspend fun deliverFollowUp(owner: LocalIdentity, item: PendingFollowUpItem, settling: Boolean = false) {
        val target = followUpTarget(owner, item)
        if (target == null || outbox.holdsMessage(target.id, item.messageId)) {
            outbox.discardFollowUp(item.id)
            return
        }
        if (!settling && contacts.isUnproven(target.id)) return
        val groups = groupManager
        if (item.kind == FollowUpKind.RELAY && groups != null && item.groupId != null) {
            pushRosterAhead(owner, groups, target, item.groupId, settling)
        }
        var encoded: ByteArray? = null
        var held = false
        val sealed = ratchet.sealIfFits(
            owner, target, item.body.encodeToByteArray(), item.messageId, item.timestamp,
            held = { (!settling && contacts.isUnproven(target.id)).also { held = it } }
        ) { candidate ->
            val frame = json.encodeToString(
                MessagePayload.serializer(),
                MessagePayload(item.messageId, item.timestamp, candidate)
            ).encodeToByteArray()
            encoded = frame
            frame.size <= FrameCodec.MAX_LEN
        }
        if (held) return
        val frame = encoded
        if (sealed == null || frame == null) {
            outbox.discardFollowUp(item.id)
            _events.tryEmit(SyncEvent.SendFailed(target.id, I18n.current.sendBodyTooLarge))
            return
        }
        outbox.enqueueFollowUp(item.id, target.id, item.messageId, frame)
        sessionsLock.withLock { sessions[target.id] }?.notifyOutbox()
    }

    private suspend fun pushRosterAhead(owner: LocalIdentity, groups: GroupManager, member: Contact, groupId: String, settling: Boolean) {
        if (!markRosterPushed(member.id, groupId)) return
        val body = groups.currentRoster(owner, groupId, ::rosterEntryFromContact) ?: return
        val msgId = Encoding.toHex(crypto.randomBytes(16))
        runCatching {
            queueOutgoing(owner, member, msgId, body, Clock.System.now().toEpochMilliseconds(), settling)
        }
    }

    private fun markRosterPushed(contactId: String, groupId: String): Boolean =
        synchronized(rosterPushedAhead) { rosterPushedAhead.add("$contactId|$groupId") }

    private fun rosterEntryFromContact(memberId: String): GroupMemberEntry? =
        contacts.get(memberId)?.takeIf { it.kind == 0 }?.let {
            GroupMemberEntry(it.id, "", it.publicSigningKey, it.publicMlDsaKey)
        }

    private fun noteGroupProtocol(contactId: String, advertised: Int) {
        val supported = advertised.coerceIn(1, GROUP_PROTOCOL_VERSION)
        runCatching {
            if (contacts.get(contactId)?.groupProto != supported) contacts.setGroupProto(contactId, supported)
        }
    }

    private sealed class NewContactAdmission {
        data object Granted : NewContactAdmission()
        data object StadiumOnly : NewContactAdmission()
        class Refused(val reason: String) : NewContactAdmission()
    }

    private fun newContactAdmission(
        peerHello: HelloPayload,
        weDialedThem: Boolean
    ): NewContactAdmission {
        if (weDialedThem) return NewContactAdmission.Granted
        if (peerHello.stadeId in pendingReAdds) return NewContactAdmission.Granted
        if (stadiumManager?.getPendingJoinForContact(peerHello.stadeId) != null) return NewContactAdmission.Granted
        return when (readInviteWindow(invitesOpenProvider, ::reportBackgroundFailure)) {
            InviteWindowStatus.Open -> NewContactAdmission.Granted
            InviteWindowStatus.Unavailable -> NewContactAdmission.Refused(I18n.current.hsInviteWindowUnavailable)
            InviteWindowStatus.Closed -> when {
                stadiumManager == null -> NewContactAdmission.Refused(I18n.current.hsNoOpenInvite)
                else -> when (readInviteWindow(stadiumAdmissionProvider, ::reportBackgroundFailure)) {
                    InviteWindowStatus.Open -> NewContactAdmission.StadiumOnly
                    InviteWindowStatus.Closed -> NewContactAdmission.Refused(I18n.current.hsNoOpenInvite)
                    InviteWindowStatus.Unavailable -> NewContactAdmission.Refused(I18n.current.hsInviteWindowUnavailable)
                }
            }
        }
    }

    private fun presentsStoredIdentity(peerHello: HelloPayload, stored: Contact): Boolean =
        peerHello.signingPublicKey.size == 32 &&
            peerHello.mldsaPublicKey.size == 1952 &&
            StadeId.derive(peerHello.signingPublicKey, peerHello.mldsaPublicKey, crypto::hash) == peerHello.stadeId &&
            stored.publicSigningKey.contentEquals(peerHello.signingPublicKey) &&
            stored.publicMlDsaKey.contentEquals(peerHello.mldsaPublicKey)

    private class KeyAttempt {
        @Volatile var verified = false
    }

    private suspend fun reserveNewKeys(peerId: String, attempt: KeyAttempt): Boolean {
        withTimeoutOrNull(UNVERIFIED_ATTEMPT_MS) {
            while (negotiationsLock.withLock { keyAttempts[peerId] }?.verified == false) delay(ATTEMPT_POLL_MS)
        }
        return negotiationsLock.withLock {
            val free = keyAttempts[peerId]?.verified != true && contacts.findByStadeId(peerId) == null
            if (free) keyAttempts[peerId] = attempt
            free
        }
    }

    private class PeerNegotiation {
        var active = 0
        val commit = Mutex()
    }

    private suspend fun negotiatingWith(peerId: String, block: suspend (Mutex) -> Established?): Established? {
        val negotiation = negotiationsLock.withLock {
            negotiations.getOrPut(peerId) { PeerNegotiation() }.also { it.active += 1 }
        }
        try {
            return runCancellable { block(negotiation.commit) }.getOrNull()
        } finally {
            withContext(NonCancellable) {
                negotiationsLock.withLock {
                    negotiation.active -= 1
                    if (negotiation.active == 0) negotiations.remove(peerId)
                }
            }
        }
    }

    private suspend fun keepsCurrentKeys(contactId: String, sessionSerialAtStart: Long): Boolean = sessionsLock.withLock {
        contactId in unregisteredKeys || sessions[contactId]?.let {
            (it.provenSerial == UNPROVEN_SERIAL || it.provenSerial > sessionSerialAtStart) && it.isAlive() && !it.isStale()
        } == true
    }

    private class SessionConfirmation(val ratchetState: ByteArray, val earlyRecord: SyncRecord?)

    private suspend fun confirmWithPeer(
        connection: Connection,
        proposed: RatchetSessions.ProposedSession
    ): SessionConfirmation? {
        val probeId = Encoding.toHex(crypto.randomBytes(16))
        val probeRecord = probeRecord(probeId) { body, timestamp -> proposed.seal(body, probeId, timestamp) }
        return withTimeoutOrNull(HANDSHAKE_STEP_MS) {
            sendActive(connection, FrameCodec.encode(probeRecord))
            awaitConfirmation(connection, proposed, probeId)
        }
    }

    private inline fun probeRecord(probeId: String, seal: (ByteArray, Long) -> ByteArray): SyncRecord {
        val timestamp = Clock.System.now().toEpochMilliseconds()
        val probe = MessagePayload(probeId, timestamp, seal(encodeTypingBody(false).encodeToByteArray(), timestamp))
        return SyncRecord(RecordType.MESSAGE, json.encodeToString(MessagePayload.serializer(), probe).encodeToByteArray())
    }

    private suspend fun awaitConfirmation(
        connection: Connection,
        proposed: RatchetSessions.ProposedSession,
        probeId: String
    ): SessionConfirmation? {
        while (true) {
            val frame = connection.receive() ?: return null
            val record = FrameCodec.decode(frame) ?: continue
            when (record.type) {
                RecordType.ACK -> {
                    val ack = runCatching {
                        json.decodeFromString(AckPayload.serializer(), record.payload.decodeToString())
                    }.getOrNull()
                    if (ack?.messageId == probeId) return SessionConfirmation(proposed.snapshot(), null)
                }
                RecordType.MESSAGE, RecordType.MESSAGE_BIN -> {
                    val payload = decodeMessage(record) ?: continue
                    if (proposed.canOpen(payload.ratchetFrame, payload.messageId, payload.timestamp)) {
                        return SessionConfirmation(proposed.snapshot(), record)
                    }
                }
                RecordType.PING -> Unit
                else -> return null
            }
        }
    }

    private fun decodeMessage(record: SyncRecord): MessagePayload? =
        if (record.type == RecordType.MESSAGE_BIN) decodeBinaryPayload(record.payload)
        else runCatching {
            json.decodeFromString(MessagePayload.serializer(), record.payload.decodeToString())
        }.getOrNull()

    private suspend fun performNewContactHandshake(
        owner: LocalIdentity,
        connection: Connection,
        peerHello: HelloPayload,
        replacing: Contact?,
        ourEphemeral: HandshakeEphemeral,
        peerEphemeral: PeerEphemeral,
        admittedAsSubscriber: Boolean,
        peerHoldsSession: Boolean,
        sessionSerialAtStart: Long,
        renewing: Boolean,
        prefersConnection: Boolean,
        attempt: KeyAttempt,
        commit: Mutex
    ): Established? {
        val invite = InvitePayload(
            stadeId = peerHello.stadeId,
            nickname = sanitizeDisplayName(peerHello.nickname).ifBlank { I18n.current.unknownNickname },
            signingPublicKey = peerHello.signingPublicKey,
            handshakePublicKey = peerHello.handshakePublicKey,
            mlkemPublicKey = peerHello.mlkemPublicKey,
            mldsaPublicKey = peerHello.mldsaPublicKey,
            addresses = peerHello.addresses
        )
        val isAlice = handshakeService.isAlice(owner, invite)
        val needsConfirmation = replacing == null && peerHoldsSession
        val kemCt: ByteArray
        val kemSs: ByteArray
        if (isAlice) {
            val enc = handshakeService.encapsulateForPeer(peerEphemeral.kemPub)
            kemCt = enc.ciphertext
            kemSs = enc.sharedSecret
            if (needsConfirmation && !(reserveNewKeys(peerHello.stadeId, attempt) && sendKemOffer(connection, kemCt))) return null
        } else {
            val frame = withTimeoutOrNull(45_000) { connection.receive() } ?: return null
            val rec = FrameCodec.decode(frame) ?: return null
            if (rec.type != RecordType.KEM_OFFER) return null
            val offer = runCatching {
                json.decodeFromString(KemOfferPayload.serializer(), rec.payload.decodeToString())
            }.getOrNull() ?: return null
            kemCt = offer.ciphertext
            kemSs = runCatching { handshakeService.decapsulate(ourEphemeral, kemCt) }.getOrNull() ?: run {
                _events.tryEmit(SyncEvent.HandshakeRejected(I18n.current.hsMlkemDecapFailed, peerHello.stadeId))
                return null
            }
        }

        val rootKey = runCatching {
            handshakeService.deriveRootKey(owner, invite, ourEphemeral, peerEphemeral, kemCt, kemSs)
        }.getOrNull() ?: return null

        val nickname = sanitizeDisplayName(peerHello.nickname)
            .ifBlank { I18n.current.contactNameFallback(peerHello.stadeId.takeLast(4)) }
        val confirmation = if (!needsConfirmation) null else {
            val draft = Contact(
                id = peerHello.stadeId, ownerId = owner.id, nickname = nickname,
                publicSigningKey = peerHello.signingPublicKey, publicHandshakeKey = peerHello.handshakePublicKey,
                publicMlKemKey = peerHello.mlkemPublicKey, publicMlDsaKey = peerHello.mldsaPublicKey,
                rootKey = rootKey, ratchetState = null, isAlice = isAlice,
                verified = false, lastSeen = 0L, createdAt = 0L
            )
            confirmWithPeer(connection, ratchet.propose(owner, draft)) ?: return null
        }
        return commit.withLock {
            val current = contacts.findByStadeId(peerHello.stadeId)
            if (current != null && current.ownerId != owner.id) return@withLock null
            val allowed = when {
                needsConfirmation -> true
                replacing != null -> current?.rootKey?.contentEquals(replacing.rootKey) == true &&
                    !keepsCurrentKeys(replacing.id, sessionSerialAtStart)
                current == null -> true
                else -> !isAlice && prefersConnection && contacts.isUnproven(current.id)
            }
            if (!allowed) return@withLock null
            if (isAlice && !needsConfirmation && !sendKemOffer(connection, kemCt)) return@withLock null
            val save: suspend () -> Contact = {
                contacts.addFromHandshake(
                    owner = owner,
                    nickname = nickname,
                    peerSigningKey = peerHello.signingPublicKey,
                    peerHandshakeKey = peerHello.handshakePublicKey,
                    peerMlKemKey = peerHello.mlkemPublicKey,
                    peerMlDsaKey = peerHello.mldsaPublicKey,
                    rootKey = rootKey,
                    isAlice = isAlice,
                    addresses = peerHello.addresses,
                    kind = kindFor(owner, peerHello, current, admittedAsSubscriber, renewing),
                    replacing = current,
                    ratchetState = confirmation?.ratchetState,
                    unproven = !needsConfirmation
                )
            }
            sessionsLock.withLock { unregisteredKeys[peerHello.stadeId] = connection }
            val saved = runCancellable { ratchet.replaceContact(peerHello.stadeId, save) }.getOrNull() ?: return@withLock null
            Established(saved, true, confirmation?.earlyRecord)
        }
    }

    private suspend fun sendKemOffer(connection: Connection, ciphertext: ByteArray): Boolean {
        val record = SyncRecord(
            RecordType.KEM_OFFER,
            json.encodeToString(KemOfferPayload.serializer(), KemOfferPayload(ciphertext)).encodeToByteArray()
        )
        return withTimeoutOrNull(HANDSHAKE_STEP_MS) {
            runCancellable { sendActive(connection, FrameCodec.encode(record)) }.isSuccess
        } == true
    }

    private fun kindFor(
        owner: LocalIdentity,
        peerHello: HelloPayload,
        current: Contact?,
        admittedAsSubscriber: Boolean,
        renewing: Boolean
    ): Int {
        val weAreStadiumJoining = stadiumManager?.getPendingJoinForContact(peerHello.stadeId) != null
        val reAdd = peerHello.reAddRequest || peerHello.stadeId in pendingReAdds
        val hasLocalStadiumRecord = current?.kind == 1 && stadiumManager?.let { manager ->
            manager.stadiumsForContact(current.id).isNotEmpty() ||
                manager.allStadiums(owner.id).any { it.creatorStadeId == current.id }
        } == true
        return when {
            current?.kind == 0 -> 0
            weAreStadiumJoining || hasLocalStadiumRecord || admittedAsSubscriber -> 1
            renewing && current != null -> current.kind
            current?.kind == 2 && !reAdd -> 2
            else -> 0
        }
    }

    internal fun selfAddressesFor(peerAddress: String): List<String> {
        val all = runCatching { selfAddressesProvider() }.getOrDefault(emptyList())
        return shareableAddresses(all, peerAddress)
    }

    private fun transcriptCommitment(hello: HelloPayload): ByteArray =
        crypto.hash(handshakeTranscriptBody(hello))

    companion object {
    }

    private inner class ContactSession(
        private val parent: CoroutineScope,
        private val owner: LocalIdentity,
        private val contact: Contact,
        @Volatile private var connection: Connection,
        private val peerWireProtocol: Int,
        private val isNew: Boolean,
        private val earlyRecord: SyncRecord?
    ) {
        private val outboxSignal = MutableSharedFlow<Unit>(replay = 1, extraBufferCapacity = 8)
        @Volatile private var rootJob: Job? = null
        @Volatile private var cancelRequested = false
        private val liveness = RemoteLiveness(nowMs)

        @Volatile var provenSerial = UNPROVEN_SERIAL
        @Volatile private var probeId: String? = null

        fun notifyOutbox() { outboxSignal.tryEmit(Unit) }

        fun isAlive(): Boolean = !cancelRequested && rootJob?.isActive != false

        fun isStale(): Boolean = liveness.quietForMs(connection) > STALE_SESSION_MS

        fun remoteAddress(): String = connection.remoteAddress

        fun cancel() {
            cancelRequested = true
            rootJob?.cancel()
        }

        suspend fun cancelAndJoin() {
            cancelRequested = true
            val job = rootJob
            if (job != null) {
                job.cancel()
                runCatching { job.join() }
            }
        }

        suspend fun run() = coroutineScope {
            rootJob = coroutineContext[Job]
            if (retired || cancelRequested) {
                runCancellable { connection.close() }
                return@coroutineScope
            }
            launch {
                if (provenSerial == UNPROVEN_SERIAL) runCancellable { if (isNew) requestProof() else acceptProof() }
                runCatching { deliverFollowUps(owner) }
            }
            val sender = launch { runSender(this@coroutineScope) }
            val receiver = launch { runReceiver(this@coroutineScope) }
            val pinger = launch { runPinger() }
            val watchdog = launch { runWatchdog() }
            try {
                receiver.join()
            } finally {
                sender.cancel()
                pinger.cancel()
                watchdog.cancel()
                runCancellable { connection.close() }
            }
        }

        private suspend fun requestProof() {
            val id = Encoding.toHex(crypto.randomBytes(16))
            val record = probeRecord(id) { body, timestamp -> ratchet.seal(owner, contact, body, id, timestamp) }
            probeId = id
            sendActive(connection, FrameCodec.encode(record))
        }

        private suspend fun acceptProof() {
            probeId = null
            if (!settle(owner, contact)) return
            sessionsLock.withLock {
                latestSessionSerial += 1
                provenSerial = latestSessionSerial
            }
            deliverFollowUps(owner)
        }

        private suspend fun runSender(scope: CoroutineScope) {
            if (!drainOutbox(scope)) return
            outboxSignal.collect {
                if (!scope.isActive) return@collect
                if (!drainOutbox(scope)) return@collect
            }
        }


        private fun toWireRecord(stored: ByteArray): SyncRecord {
            if (peerWireProtocol < WIRE_PROTOCOL_VERSION) {
                return SyncRecord(RecordType.MESSAGE, stored)
            }
            val parsed = runCatching {
                json.decodeFromString(MessagePayload.serializer(), stored.decodeToString())
            }.getOrNull() ?: return SyncRecord(RecordType.MESSAGE, stored)
            val binary = encodeBinaryPayload(parsed) ?: return SyncRecord(RecordType.MESSAGE, stored)
            return SyncRecord(RecordType.MESSAGE_BIN, binary)
        }

        private suspend fun drainOutbox(scope: CoroutineScope): Boolean {
            val pendingIds = runCatching { outbox.pendingIds(contact.id) }.getOrNull() ?: return true
            for (id in pendingIds) {
                if (!scope.isActive) return false
                val item = runCatching { outbox.item(id) }.getOrNull() ?: continue
                if (item.payload.size > FrameCodec.MAX_LEN) {
                    outbox.remove(item.id)
                    _events.tryEmit(SyncEvent.SendFailed(contact.id, I18n.current.sendBodyTooLarge))
                    continue
                }
                val record = toWireRecord(item.payload)
                if (record.payload.size > FrameCodec.MAX_LEN) {
                    outbox.remove(item.id)
                    _events.tryEmit(SyncEvent.SendFailed(contact.id, I18n.current.sendBodyTooLarge))
                    continue
                }
                val ok = runCatching {
                    sendActive(connection, FrameCodec.encode(record))
                }.isSuccess
                if (!ok) {
                    scope.cancel()
                    return false
                }
                outbox.bump(item.id)
            }
            return true
        }

        private suspend fun runReceiver(scope: CoroutineScope) {
            earlyRecord?.let { receiveRecord(it) }
            while (scope.isActive) {
                val frame = runCancellable { connection.receive() }.getOrNull() ?: return
                if (retired) return
                val record = FrameCodec.decode(frame) ?: continue
                receiveRecord(record)
            }
        }

        private suspend fun receiveRecord(record: SyncRecord) {
            liveness.authenticatedRecordReceived()
            repeat(RECEIVE_ATTEMPTS) { attempt ->
                try {
                    return handleRecord(record)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Throwable) {
                    if (retired) return
                    if (attempt < RECEIVE_ATTEMPTS - 1) delay(RECEIVE_RETRY_MS shl attempt)
                }
            }
        }

        private suspend fun runPinger() {
            try {
                if (!isNew) delay(PING_INTERVAL_MS)
                while (true) {
                    runCatching {
                        sendActive(connection, FrameCodec.encode(SyncRecord(RecordType.PING, ByteArray(0))))
                    }.getOrElse {
                        runCancellable { connection.close() }
                        return
                    }
                    delay(PING_INTERVAL_MS)
                }
            } catch (_: CancellationException) {
            }
        }

        private suspend fun runWatchdog() {
            try {
                while (true) {
                    delay(WATCHDOG_TICK_MS)
                    if (followUpsHeld) runCancellable { deliverFollowUps(owner) }
                    if (liveness.quietForMs(connection) > SILENCE_LIMIT_MS) {
                        runCancellable { connection.close() }
                        return
                    }
                }
            } catch (_: CancellationException) {
            }
        }

        private fun peerGroupProto(contactId: String): Int =
            runCatching { contacts.get(contactId)?.groupProto }.getOrNull() ?: 1

        private fun applyGroupFrameLocked(
            groups: GroupManager,
            rawFrame: String,
            envelopeId: String,
            envelopeTimestamp: Long
        ): suspend () -> Unit {
            val frame = groups.parseFrame(rawFrame) ?: return NO_FOLLOW_UP
            if (frame.messageId != envelopeId || frame.timestamp != envelopeTimestamp) return NO_FOLLOW_UP
            if (frame.senderId == owner.stadeId) return NO_FOLLOW_UP
            if (groups.getGroup(frame.groupId)?.ownerId != owner.id) return NO_FOLLOW_UP
            if (!groups.isMember(frame.groupId, contact.id)) return NO_FOLLOW_UP
            if (!groups.isMember(frame.groupId, frame.senderId)) return NO_FOLLOW_UP

            if (groups.memberIdentity(frame.groupId, frame.senderId)?.hasIdentity != true) {
                val adopted = rosterEntryFromContact(frame.senderId)?.let {
                    bestEffort(false) { groups.setMemberIdentity(frame.groupId, it) }
                } ?: false
                if (!adopted) throw EnvelopeDeferred()
            }
            if (!groups.verifyFrame(frame, requirePostQuantum = contact.id != frame.senderId)) return NO_FOLLOW_UP

            val payload = frame.payload
            val accepted: (suspend () -> Unit)? = when {
                payload.startsWith(GRP_ACT_REACTION) -> {
                    val wrapper = parseReactionWrapper(payload.removePrefix(GRP_ACT_REACTION))
                    when {
                        wrapper == null -> null
                        !messages.isGroupMessageIn(wrapper.targetMessageId, frame.groupId) -> NO_FOLLOW_UP
                        else -> {
                            if (wrapper.add) messages.upsertReaction(wrapper.targetMessageId, frame.senderId, wrapper.emoji)
                            else messages.deleteReaction(wrapper.targetMessageId, frame.senderId)
                            followUp { _events.tryEmit(SyncEvent.ReactionUpdated(wrapper.targetMessageId)) }
                        }
                    }
                }
                payload.startsWith(GRP_ACT_RECEIPT) -> {
                    val target = payload.removePrefix(GRP_ACT_RECEIPT)
                    if (target.isEmpty()) null else {
                        if (messages.isGroupMessageIn(target, frame.groupId)) {
                            bestEffort(false) { groups.recordDelivery(target, frame.senderId) }
                        }
                        NO_FOLLOW_UP
                    }
                }
                payload.startsWith(GRP_ACT_KICK) -> {
                    groups.applyKick(frame.groupId, frame.senderId, payload.removePrefix(GRP_ACT_KICK), owner.stadeId, frame.messageId)
                        ?.let { outcome ->
                            followUp {
                                _events.tryEmit(
                                    if (outcome.wasSelf) SyncEvent.RemovedFromGroup(outcome.groupId, outcome.groupName)
                                    else SyncEvent.GroupMemberRemoved(outcome.groupId)
                                )
                            }
                        }
                }
                payload == GRP_ACT_LEAVE -> {
                    groups.applyMemberLeft(frame.groupId, frame.senderId)
                        ?.let { groupId -> followUp { _events.tryEmit(SyncEvent.GroupMemberRemoved(groupId)) } }
                }
                else -> {
                    val saved = groups.saveIncomingGroupMessage(
                        frame.groupId, frame.messageId, frame.senderId, payload, frame.timestamp
                    )
                    if (!saved) null else {
                        if (contact.id != frame.senderId) recordDeliveryReceipt(groups, frame, envelopeId)
                        followUp { _events.tryEmit(SyncEvent.GroupMessageReceived(frame.groupId)) }
                    }
                }
            }
            if (accepted == null) return NO_FOLLOW_UP
            recordGroupRelay(groups, frame, rawFrame, envelopeId)
            return followUp {
                accepted()
                deliverFollowUps(owner)
            }
        }

        private fun relayTarget(memberId: String): Contact? =
            contacts.get(memberId)
                ?.takeIf { it.ownerId == owner.id && it.groupProto >= GROUP_PROTOCOL_VERSION }

        private fun recordFollowUp(
            kind: FollowUpKind,
            envelopeId: String,
            targetContactId: String,
            groupId: String?,
            body: String,
            messageId: String = Encoding.toHex(crypto.randomBytes(16)),
            timestamp: Long = Clock.System.now().toEpochMilliseconds()
        ) {
            outbox.recordFollowUp(owner.id, kind, contact.id, envelopeId, targetContactId, groupId, messageId, timestamp, body)
        }

        private fun recordDeliveryReceipt(groups: GroupManager, frame: GroupFrame, envelopeId: String) {
            val via = relayTarget(contact.id) ?: return
            val messageId = Encoding.toHex(crypto.randomBytes(16))
            val timestamp = Clock.System.now().toEpochMilliseconds()
            val signed = groups.signFrame(
                owner, frame.groupId, messageId, timestamp,
                listOf(frame.senderId), GRP_ACT_RECEIPT + frame.messageId
            )
            recordFollowUp(FollowUpKind.RECEIPT, envelopeId, via.id, frame.groupId, signed, messageId, timestamp)
        }

        private fun recordGroupRelay(groups: GroupManager, frame: GroupFrame, rawFrame: String, envelopeId: String) {
            if (frame.needsRelayTo.isEmpty()) return
            val members = groups.getMembers(frame.groupId)
            val skip = setOf(owner.stadeId, contact.id, frame.senderId)
            val pending = frame.needsRelayTo.filter { it in members && it !in skip }
            if (pending.isEmpty()) return
            val reachable = pending.filter { relayTarget(it) != null }
            val targets = if (reachable.size == pending.size) reachable else members.filter { it !in skip }
            for (memberId in targets) {
                val member = relayTarget(memberId) ?: continue
                recordFollowUp(FollowUpKind.RELAY, envelopeId, member.id, frame.groupId, rawFrame, frame.messageId, frame.timestamp)
            }
        }

        private fun storeDirectChatLocked(payload: MessagePayload, bodyStr: String): dev.stade.message.Message? {
            if ((contacts.get(contact.id)?.kind ?: 0) != 0) return null
            val tag = parseVanishTag(bodyStr)
            val now = Clock.System.now().toEpochMilliseconds()
            val sweepable = tag == null || vanish.ensureSweepableSessionLocked(contact.id, tag.sessionId, tag.deadlineAtMs, now)
            if (!sweepable) return null
            return messages.saveIncoming(payload.messageId, contact.id, tag?.innerBody ?: bodyStr, payload.timestamp, tag?.sessionId)
        }

        private fun durableReply(envelopeId: String, body: String): suspend () -> Unit {
            recordFollowUp(FollowUpKind.REPLY, envelopeId, contact.id, null, body)
            return followUp { deliverFollowUps(owner) }
        }

        private fun isReleasableStadiumContact(stadiums: StadiumManager): Boolean {
            val fresh = contacts.get(contact.id)
            return fresh != null && fresh.kind == 1 &&
                stadiums.stadiumsForContact(contact.id).isEmpty() &&
                stadiums.allStadiums(owner.id).none { it.creatorStadeId == contact.id } &&
                (groupManager?.groupsForContact(contact.id) ?: emptyList()).isEmpty() &&
                messages.lastMessage(contact.id) == null
        }

        private fun hasStadiumOrGroupRelation(stadiums: StadiumManager?): Boolean {
            if (stadiums == null) return true
            return stadiums.stadiumsForContact(contact.id).isNotEmpty() ||
                stadiums.allStadiums(owner.id).any { it.creatorStadeId == contact.id } ||
                stadiums.getPendingJoinForContact(contact.id) != null ||
                (groupManager?.groupsForContact(contact.id) ?: emptyList()).isNotEmpty()
        }

        private fun releaseFollowUp(releasable: Boolean): suspend () -> Unit =
            if (!releasable) NO_FOLLOW_UP
            else followUp { _events.tryEmit(SyncEvent.StadiumContactReleased(contact.id, forget = false)) }

        private fun isDirectContact(): Boolean = (contacts.get(contact.id)?.kind ?: 0) == 0

        private fun applyBodyLocked(payload: MessagePayload, bodyStr: String): suspend () -> Unit {
            val groups = groupManager
            val stadiums = stadiumManager
            return when {
                bodyStr == PROMOTE_TO_CONTACT_PREFIX -> {
                    bestEffort(Unit) {
                        val fresh = contacts.get(contact.id)
                        if (fresh != null && fresh.kind != 0 && hasStadiumOrGroupRelation(stadiums)) {
                            contacts.setKind(contact.id, 0)
                        }
                    }
                    NO_FOLLOW_UP
                }
                bodyStr.startsWith(REACTION_BODY_PREFIX) -> {
                    val wrapper = if (isDirectContact()) parseReactionWrapper(bodyStr) else null
                    if (wrapper == null || !messages.isMessageInChatWith(wrapper.targetMessageId, contact.id)) NO_FOLLOW_UP else {
                        if (wrapper.add) messages.upsertReaction(wrapper.targetMessageId, contact.id, wrapper.emoji)
                        else messages.deleteReaction(wrapper.targetMessageId, contact.id)
                        followUp { _events.tryEmit(SyncEvent.ReactionUpdated(wrapper.targetMessageId)) }
                    }
                }
                bodyStr.startsWith(AVATAR_BODY_PREFIX) -> {
                    if (!isDirectContact()) NO_FOLLOW_UP else {
                        contacts.setAvatar(contact.id, parseAvatarBody(bodyStr))
                        followUp { _events.tryEmit(SyncEvent.AvatarUpdated(contact.id)) }
                    }
                }
                bodyStr.startsWith(PROFILE_BODY_PREFIX) -> {
                    val parsed = if (isDirectContact()) parseProfileBody(bodyStr) else null
                    if (parsed == null) NO_FOLLOW_UP else {
                        val (status, bio) = parsed
                        contacts.setProfile(contact.id, sanitizeDisplayName(bio, MAX_BIO_LEN), status)
                        followUp { _events.tryEmit(SyncEvent.ProfileUpdated(contact.id)) }
                    }
                }
                bodyStr.startsWith(TYPING_BODY_PREFIX) -> {
                    val typing = if (isDirectContact()) parseTypingBody(bodyStr) else null
                    if (typing == null) NO_FOLLOW_UP else followUp { _events.tryEmit(SyncEvent.TypingChanged(contact.id, typing)) }
                }
                bodyStr.startsWith(VANISH_START_PREFIX) -> {
                    val wrapper = if (isDirectContact()) parseVanishStartBody(bodyStr) else null
                    if (wrapper != null) {
                        vanish.adoptRemoteStartLocked(
                            contact.id, wrapper.sessionId, wrapper.startedAt, wrapper.durationMs,
                            Clock.System.now().toEpochMilliseconds()
                        )
                    }
                    NO_FOLLOW_UP
                }
                bodyStr.startsWith(VANISH_CANCEL_PREFIX) -> {
                    val sessionId = if (isDirectContact()) parseVanishCancelBody(bodyStr) else null
                    if (sessionId != null) vanish.cancelSessionLocked(contact.id, sessionId)
                    NO_FOLLOW_UP
                }
                groups != null && bodyStr.startsWith(GRP_FRAME_PREFIX) ->
                    applyGroupFrameLocked(groups, bodyStr, payload.messageId, payload.timestamp)
                groups != null && bodyStr.startsWith(GRP_ROSTER_PREFIX) -> {
                    val update = groups.handleRoster(owner.id, contact.id, bodyStr)
                    if (update == null) NO_FOLLOW_UP else {
                        bestEffort(false) { groups.setMemberIdentity(update.groupId, groups.selfRosterEntry(owner)) }
                        groups.adoptIdentities(owner, update.groupId, ::rosterEntryFromContact)
                        if (!update.changed) NO_FOLLOW_UP
                        else followUp { _events.tryEmit(SyncEvent.GroupRosterUpdated(update.groupId)) }
                    }
                }
                groups != null && bodyStr.startsWith(GRP_RXN_PREFIX) -> {
                    val stripped = bodyStr.removePrefix(GRP_RXN_PREFIX)
                    val colonIdx = stripped.indexOf(':')
                    val reactedGroupId = stripped.substring(0, colonIdx.coerceAtLeast(0))
                    val wrapper = if (reactedGroupId in groups.groupsForContact(contact.id)) {
                        parseReactionWrapper(stripped.substring(colonIdx + 1))
                            ?.takeIf { messages.isGroupMessageIn(it.targetMessageId, reactedGroupId) }
                    } else null
                    if (wrapper == null) NO_FOLLOW_UP else {
                        if (wrapper.add) messages.upsertReaction(wrapper.targetMessageId, contact.id, wrapper.emoji)
                        else messages.deleteReaction(wrapper.targetMessageId, contact.id)
                        followUp { _events.tryEmit(SyncEvent.ReactionUpdated(wrapper.targetMessageId)) }
                    }
                }
                groups != null && bodyStr.startsWith(GRP_MSG_PREFIX) -> {
                    val groupId = groups.handleIncomingGroupMsg(contact.id, payload.messageId, bodyStr, payload.timestamp)
                    if (groupId == null) NO_FOLLOW_UP else followUp { _events.tryEmit(SyncEvent.GroupMessageReceived(groupId)) }
                }
                groups != null && bodyStr.startsWith(GRP_JOIN_PREFIX) -> {
                    val welcomeBody = groups.handleJoinRequest(contact.id, bodyStr)
                    if (welcomeBody == null) NO_FOLLOW_UP else {
                        val joinedGroupId = bodyStr.removePrefix(GRP_JOIN_PREFIX).substringBefore(':')
                        bestEffort(false) { groups.setMemberIdentity(joinedGroupId, groups.selfRosterEntry(owner)) }
                        groups.adoptIdentities(owner, joinedGroupId, ::rosterEntryFromContact)
                        val rosterBody = groups.currentRoster(owner, joinedGroupId, ::rosterEntryFromContact)
                        val joinerBody = if (rosterBody != null && peerGroupProto(contact.id) >= GROUP_PROTOCOL_VERSION) rosterBody else welcomeBody
                        val others = groups.getMembers(joinedGroupId).filter { it != contact.id }
                            .mapNotNull { memberId -> contacts.get(memberId)?.takeIf { it.ownerId == owner.id } }
                            .map { member -> member to (if (rosterBody != null && member.groupProto >= GROUP_PROTOCOL_VERSION) rosterBody else welcomeBody) }
                        recordFollowUp(FollowUpKind.REPLY, payload.messageId, contact.id, joinedGroupId, joinerBody)
                        for ((member, body) in others) {
                            recordFollowUp(FollowUpKind.ROSTER, payload.messageId, member.id, joinedGroupId, body)
                        }
                        followUp { deliverFollowUps(owner) }
                    }
                }
                groups != null && bodyStr.startsWith(GRP_WELCOME_PREFIX) -> {
                    groups.handleGroupWelcome(owner.id, contact.id, bodyStr)
                    val welcomedGroupId = bodyStr.removePrefix(GRP_WELCOME_PREFIX).substringBefore(':')
                    if (groups.getGroup(welcomedGroupId) != null) {
                        bestEffort(false) { groups.setMemberIdentity(welcomedGroupId, groups.selfRosterEntry(owner)) }
                        groups.adoptIdentities(owner, welcomedGroupId, ::rosterEntryFromContact)
                    }
                    NO_FOLLOW_UP
                }
                groups != null && bodyStr.startsWith(GRP_INV_PREFIX) -> {
                    val parsed = if (isDirectContact()) {
                        bestEffort(null) { groups.parseInviteLink(bodyStr.removePrefix(GRP_INV_PREFIX)) }
                            ?.takeIf { it.creatorStadeId == contact.id }
                    } else null
                    val stored = parsed != null && bestEffort(false) {
                        groups.storePendingJoin(
                            parsed.creatorStadeId,
                            dev.stade.group.PendingJoinData(parsed.groupId, parsed.groupName, parsed.inviteToken)
                        )
                        true
                    }
                    if (parsed == null || !stored) NO_FOLLOW_UP else {
                        val joinRequest = durableReply(payload.messageId, "$GRP_JOIN_PREFIX${parsed.groupId}:${parsed.inviteToken}")
                        followUp {
                            joinRequest()
                            _events.tryEmit(SyncEvent.GroupInviteReceived(parsed.groupId, parsed.groupName))
                        }
                    }
                }
                groups != null && bodyStr.startsWith(GRP_KICK_PREFIX) -> {
                    groups.handleKick(contact.id, bodyStr, owner.stadeId)?.let { outcome ->
                        followUp {
                            _events.tryEmit(
                                if (outcome.wasSelf) SyncEvent.RemovedFromGroup(outcome.groupId, outcome.groupName)
                                else SyncEvent.GroupMemberRemoved(outcome.groupId)
                            )
                        }
                    } ?: NO_FOLLOW_UP
                }
                groups != null && bodyStr.startsWith(GRP_LEAVE_PREFIX) -> {
                    groups.handleMemberLeft(contact.id, bodyStr)
                        ?.let { groupId -> followUp { _events.tryEmit(SyncEvent.GroupMemberRemoved(groupId)) } }
                        ?: NO_FOLLOW_UP
                }
                stadiums != null && bodyStr.startsWith(STD_JOIN_PREFIX) -> {
                    stadiums.handleJoinRequest(contact.id, bodyStr)?.let { durableReply(payload.messageId, it) }
                        ?: releaseFollowUp(isReleasableStadiumContact(stadiums))
                }
                stadiums != null && bodyStr.startsWith(STD_WELCOME_PREFIX) -> {
                    stadiums.handleStadiumWelcome(owner.id, contact.id, bodyStr)
                    NO_FOLLOW_UP
                }
                stadiums != null && bodyStr.startsWith(STD_LEAVE_PREFIX) -> {
                    val left = stadiums.handleLeaveRequest(contact.id, bodyStr) != null
                    releaseFollowUp(left && isReleasableStadiumContact(stadiums))
                }
                stadiums != null && bodyStr.startsWith(STD_DELETE_PREFIX) -> {
                    val stadiumId = bodyStr.removePrefix(STD_DELETE_PREFIX)
                    if (!stadiums.handleStadiumDeletedByOwner(contact.id, stadiumId)) NO_FOLLOW_UP else {
                        val release = releaseFollowUp(isReleasableStadiumContact(stadiums))
                        followUp {
                            _events.tryEmit(SyncEvent.StadiumDeleted(stadiumId))
                            release()
                        }
                    }
                }
                stadiums != null && bodyStr.startsWith(STD_INV_PREFIX) -> {
                    if (!isDirectContact()) NO_FOLLOW_UP
                    else followUp { _events.tryEmit(SyncEvent.StadiumInviteReceived(bodyStr.removePrefix(STD_INV_PREFIX))) }
                }
                stadiums != null && bodyStr.startsWith(STD_COUNT_REQUEST_PREFIX) -> {
                    stadiums.handleCountRequest(contact.id, bodyStr)?.let { durableReply(payload.messageId, it) } ?: NO_FOLLOW_UP
                }
                stadiums != null && bodyStr.startsWith(STD_COUNT_PREFIX) -> {
                    stadiums.handleCountUpdate(contact.id, bodyStr)
                    NO_FOLLOW_UP
                }
                stadiums != null && bodyStr.startsWith(STD_ABOUT_PREFIX) -> {
                    stadiums.handleAboutUpdate(contact.id, bodyStr)
                    NO_FOLLOW_UP
                }
                stadiums != null && bodyStr.startsWith(STD_MSG_DELETE_PREFIX) -> {
                    val stripped = bodyStr.removePrefix(STD_MSG_DELETE_PREFIX)
                    val colonIdx = stripped.indexOf(':')
                    if (colonIdx < 0) NO_FOLLOW_UP else {
                        val stadiumId = stripped.substring(0, colonIdx)
                        val deletedMessageId = stripped.substring(colonIdx + 1)
                        if (!stadiums.handleMessageDeletedByOwner(contact.id, stadiumId, deletedMessageId)) NO_FOLLOW_UP
                        else followUp { _events.tryEmit(SyncEvent.StadiumMessageDeleted(stadiumId, deletedMessageId)) }
                    }
                }
                stadiums != null && bodyStr.startsWith(STD_MSG_PREFIX) -> applyStadiumBroadcastLocked(stadiums, payload, bodyStr)
                else -> {
                    val stored = storeDirectChatLocked(payload, bodyStr)
                    if (stored == null) NO_FOLLOW_UP else {
                        contacts.markSeen(contact.id, payload.timestamp)
                        followUp { _events.tryEmit(SyncEvent.MessageReceived(contact.id, payload.messageId)) }
                    }
                }
            }
        }

        private fun applyStadiumBroadcastLocked(stadiums: StadiumManager, payload: MessagePayload, bodyStr: String): suspend () -> Unit {
            val stripped = bodyStr.removePrefix(STD_MSG_PREFIX)
            val colonIdx = stripped.indexOf(':')
            if (colonIdx < 0) return NO_FOLLOW_UP
            val stadiumId = stripped.substring(0, colonIdx)
            val rest = stripped.substring(colonIdx + 1)
            val newlineIdx = rest.indexOf('\n')
            if (newlineIdx < 0) return NO_FOLLOW_UP
            val memberCount = rest.substring(0, newlineIdx).toLongOrNull() ?: return NO_FOLLOW_UP
            val stadium = stadiums.getStadium(stadiumId) ?: return NO_FOLLOW_UP
            if (stadium.isOwner || stadium.creatorStadeId != contact.id) return NO_FOLLOW_UP
            val stored = stadiums.handleIncomingBroadcast(stadiumId, payload.messageId, memberCount, rest.substring(newlineIdx + 1), payload.timestamp)
            return if (!stored) NO_FOLLOW_UP else followUp { _events.tryEmit(SyncEvent.StadiumMessageReceived(stadiumId)) }
        }

        private suspend fun acknowledgeDuplicate(messageId: String) {
            runCatching { deliverFollowUps(owner) }
            val ack = AckPayload(messageId)
            runCatching {
                sendActive(connection, FrameCodec.encode(SyncRecord(RecordType.ACK, json.encodeToString(AckPayload.serializer(), ack).encodeToByteArray())))
            }
        }

        private suspend fun handleRecord(record: SyncRecord) {
            when (record.type) {
                RecordType.MESSAGE, RecordType.MESSAGE_BIN -> {
                    val payload = decodeMessage(record) ?: return
                    if (messages.isEnvelopeProcessed(payload.messageId, contact.id)) {
                        acknowledgeDuplicate(payload.messageId)
                        return
                    }
                    val followUp = try {
                        vanish.withLock(contact.id) {
                            if (messages.isEnvelopeProcessed(payload.messageId, contact.id)) return@withLock ALREADY_PROCESSED
                            ratchet.open(owner, contact, payload.ratchetFrame, payload.messageId, payload.timestamp) { plain ->
                                messages.markEnvelopeProcessed(payload.messageId, contact.id, Clock.System.now().toEpochMilliseconds())
                                applyBodyLocked(payload, plain.decodeToString())
                            }
                        }
                    } catch (_: EnvelopeDeferred) {
                        return
                    }
                    if (followUp === ALREADY_PROCESSED) {
                        acknowledgeDuplicate(payload.messageId)
                        return
                    }
                    if (followUp == null) {
                        _events.tryEmit(SyncEvent.DecryptFailed(contact.id))
                        return
                    }
                    followUp()

                    val ack = AckPayload(payload.messageId)
                    runCatching {
                        sendActive(connection, FrameCodec.encode(SyncRecord(RecordType.ACK, json.encodeToString(AckPayload.serializer(), ack).encodeToByteArray())))
                    }
                }
                RecordType.ACK -> {
                    val ack = runCatching {
                        json.decodeFromString(AckPayload.serializer(), record.payload.decodeToString())
                    }.getOrNull() ?: return
                    if (ack.messageId == probeId) return acceptProof()
                    messages.markDelivered(ack.messageId, contact.id)
                    outbox.removeForMessage(ack.messageId, contact.id)
                    runCatching { groupManager?.recordDelivery(ack.messageId, contact.id) }
                    val farewellForget = stadiumManager?.takeFarewellIfMatches(contact.id, ack.messageId)
                    if (farewellForget != null) {
                        _events.tryEmit(SyncEvent.StadiumContactReleased(contact.id, forget = farewellForget))
                    }
                }
                RecordType.PING -> if (provenSerial == UNPROVEN_SERIAL) acceptProof()
                RecordType.BYE -> { runCancellable { connection.close() } }
                else -> { }
            }
        }
    }

    fun isConnected(contactId: String): Boolean = _connected.value.contains(contactId)

    fun clearVersionMismatch() {
        _versionMismatch.value = null
    }

    private fun clearVersionMismatchFor(contactId: String) {
        if (_versionMismatch.value?.peerId == contactId) _versionMismatch.value = null
    }

    private fun forgotten(): Set<String> {
        if (!forgottenLoaded) {
            forgottenIds = runCatching { contacts.forgottenIds() }.getOrDefault(emptySet())
            forgottenLoaded = true
        }
        return forgottenIds
    }

    suspend fun forgetContact(contactId: String) {
        sessionsLock.withLock {
            forgottenIds = forgotten() + contactId
            runCatching { contacts.setForgottenIds(forgottenIds) }
            retireLocked(contactId)
        }
        runCatching { ratchet.forget(contactId) }
    }

    fun unforget(stadeId: String) {
        forgottenIds = forgotten() - stadeId
        runCatching { contacts.setForgottenIds(forgottenIds) }
    }

    fun markReAdd(stadeId: String) {
        pendingReAdds = pendingReAdds + stadeId
        unforget(stadeId)
    }

    fun clearReAdd(stadeId: String) {
        pendingReAdds = pendingReAdds - stadeId
    }

    suspend fun stopAccepting() {
        sessionsLock.withLock {
            accepting = false
            abandonHandshakes()
            sessions.keys.toList().forEach { retireLocked(it) }
        }
    }

    private fun retireLocked(contactId: String) {
        val retired = sessions.remove(contactId) ?: return
        runCatching { retired.cancel() }
        _connected.value = sessions.keys.toSet()
        _events.tryEmit(SyncEvent.ContactDisconnected(contactId))
    }

    suspend fun resumeAccepting() {
        sessionsLock.withLock { accepting = !retired }
    }

    suspend fun disconnectContact(contactId: String) {
        sessionsLock.withLock { retireLocked(contactId) }
    }

    suspend fun releaseContact(contactId: String) {
        disconnectContact(contactId)
        ratchet.forget(contactId)
    }

    suspend fun disconnectSessionsOn(addressPrefix: String): Int = sessionsLock.withLock {
        val doomed = sessions.filterValues { it.remoteAddress().startsWith(addressPrefix) }.keys.toList()
        doomed.forEach { retireLocked(it) }
        _connected.value = sessions.keys.toSet()
        doomed.size
    }
}

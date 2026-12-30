import Foundation
import StadeCrypto

public struct ExpectedPeer: Equatable, Sendable {
    public let stadeID: String
    public let signing: Data
    public let dsa: Data

    public init(stadeID: String, identity: PublicIdentity) {
        self.stadeID = stadeID
        signing = identity.signing
        dsa = identity.dsa
    }

    func matches(_ hello: Hello) -> Bool {
        stadeID == hello.stadeID && signing == hello.identity.signing && dsa == hello.identity.dsa
    }
}

public enum PeerAdmission: Equatable, Sendable {
    case refused
    case subscribersOnly
    case granted
}

public struct PeerRecord: Equatable, Sendable {
    public let identity: PublicIdentity
    public let isDirect: Bool
}

public struct PeerIntent: Equatable, Sendable {
    public var isForgotten = false
    public var isReAdding = false
    public var joinsStadium = false
}

public protocol HandshakeDirectory: Sendable {
    func storedPeer(stadeID: String, signingKey: Data) async throws -> PeerRecord?
    func intent(toward stadeID: String) async throws -> PeerIntent
    func admission(of stadeID: String) async throws -> PeerAdmission
    func admitsSubscribers() async throws -> Bool
    func noteVersionMismatch(with stadeID: String, peerIsNewer: Bool) async
    func noteRejection(of stadeID: String, _ reason: TextKey) async
}

extension HandshakeDirectory {
    public func noteVersionMismatch(with stadeID: String, peerIsNewer: Bool) async {}
    public func noteRejection(of stadeID: String, _ reason: TextKey) async {}
}

public struct Negotiated: Sendable {
    public enum Session: Sendable {
        case resumed
        case established(rootKey: SecretBytes, isAlice: Bool)
    }

    public let peer: Hello
    public let session: Session
    var peerHeldSession = true
    var isSubscriber = false

    var isNew: Bool {
        if case .established = session { return true }
        return false
    }

    var awaitsConfirmation: Bool { isNew && peerHeldSession }
}

enum HandshakeMilestone: Sendable {
    case asksForNewKeys
    case peerVerified
    case keysReady(Negotiated)
}

public struct HandshakeNegotiator: Sendable {
    public static let stepLimit = Duration.seconds(45)

    private let owner: LocalIdentity
    private let directory: any HandshakeDirectory
    private let addresses: [String]
    private let stepLimit: Duration

    public init(
        owner: LocalIdentity,
        directory: any HandshakeDirectory,
        addresses: [String] = [],
        stepLimit: Duration = HandshakeNegotiator.stepLimit
    ) {
        self.owner = owner
        self.directory = directory
        self.addresses = addresses
        self.stepLimit = stepLimit
    }

    public func negotiate(
        over connection: any PeerConnection, outbound: Bool, expecting expected: ExpectedPeer?
    ) async throws -> Negotiated {
        try await negotiate(over: connection, outbound: outbound, expecting: expected) { _, _ in }
    }

    func negotiate(
        over connection: any PeerConnection, outbound: Bool, expecting expected: ExpectedPeer?,
        reaching milestone: @Sendable (HandshakeMilestone, String) async throws -> Void
    ) async throws -> Negotiated {
        let ephemeral = try HandshakeEphemeral.generate()
        defer { ephemeral.erase() }
        var hello = Hello(owner: owner, ephemeral: ephemeral, nonce: try CoreCrypto.randomBytes(32))
        hello.addresses = AddressSharing.shareable(addresses, with: connection.remoteAddress)
        hello.wireProtocol = Hello.currentWireProtocol
        hello.groupProtocol = GroupWire.protocolVersion
        if outbound, let expected { hello.requestsReAdd = try await directory.intent(toward: expected.stadeID).isReAdding }
        hello.commitment = try hello.transcriptCommitment()

        if outbound { try await send(WireRecord(type: .hello, payload: hello.json), over: connection) }
        guard let peer = Hello(json: try await receive(.hello, over: connection)) else { throw ProtocolFailure.unexpectedRecord }
        let record = try await directory.storedPeer(stadeID: peer.stadeID, signingKey: peer.identity.signing)
        let stored = record?.identity
        let intent = try await directory.intent(toward: peer.stadeID)
        if !outbound, intent.isReAdding {
            hello.requestsReAdd = true
            hello.commitment = try hello.transcriptCommitment()
        }
        let greeting = WireRecord(type: .hello, payload: hello.json)
        guard peer.protocolVersion == Hello.currentProtocol else {
            guard let stored, record?.isDirect == true, stored.isSamePerson(as: peer.identity), try peer.identity.stadeID() == peer.stadeID else {
                throw ProtocolFailure.notAdmitted
            }
            if !outbound { try await send(greeting, over: connection) }
            let peerIsNewer = peer.protocolVersion > Hello.currentProtocol
            await directory.noteVersionMismatch(with: peer.stadeID, peerIsNewer: peerIsNewer)
            throw await rejection(of: peer, peerIsNewer ? .updateRequiredByYou : .updateRequiredByPeer, .versionMismatch(peerIsNewer: peerIsNewer))
        }
        try await check(peer, expected: expected, stored: stored)
        guard !intent.isForgotten || peer.requestsReAdd else { throw ProtocolFailure.notAdmitted }
        if !outbound {
            if stored == nil, try await admission(of: peer, expected: expected) == .refused { throw ProtocolFailure.notAdmitted }
            try await send(greeting, over: connection)
        }

        if stored == nil, !RootKey.isAlice(owner.id, peer.stadeID) { try await milestone(.asksForNewKeys, peer.stadeID) }
        let message = Authentication.message(
            nonce: peer.nonce, signer: hello.commitment, peer: peer.commitment,
            isStadiumJoin: intent.joinsStadium, lacksContact: stored == nil, linkBinding: connection.linkBinding
        )
        let authentication = Authentication(stadeID: owner.id, signature: try owner.sign(message), isStadiumJoin: intent.joinsStadium, lacksContact: stored == nil)
        try await send(WireRecord(type: .auth, payload: authentication.json), over: connection)
        guard let answer = Authentication(json: try await receive(.auth, over: connection)) else { throw ProtocolFailure.unexpectedRecord }
        guard answer.stadeID == peer.stadeID else { throw await rejection(of: peer, .hsAuthStadeIdMismatch, .identityMismatch) }
        let answered = Authentication.message(
            nonce: hello.nonce, signer: peer.commitment, peer: hello.commitment,
            isStadiumJoin: answer.isStadiumJoin, lacksContact: answer.lacksContact, linkBinding: connection.linkBinding
        )
        let isClassicalValid = CoreCrypto.verifyEd25519(
            publicKey: peer.identity.signing, message: answered, signature: answer.signature.ed25519
        )
        let isPostQuantumValid = CoreCrypto.verifyMLDSA65(
            publicKey: peer.identity.dsa, message: answered, signature: answer.signature.dsa
        )
        guard isClassicalValid, isPostQuantumValid else {
            let reason: TextKey = isPostQuantumValid ? .hsEdInvalid : isClassicalValid ? .hsMldsaInvalid : .hsSignaturesInvalid
            throw await rejection(of: peer, reason, .signatureRejected)
        }

        try await milestone(.peerVerified, peer.stadeID)
        if stored != nil, !answer.lacksContact { return Negotiated(peer: peer, session: .resumed) }
        switch try await admission(of: peer, expected: expected) {
        case .granted: break
        case .subscribersOnly where answer.isStadiumJoin: break
        case .subscribersOnly, .refused: throw await rejection(of: peer, .hsNoOpenInvite, .notAdmitted)
        }
        var isSubscriber = false
        if answer.isStadiumJoin, expected == nil { isSubscriber = try await directory.admitsSubscribers() }
        return try await establish(with: peer, ephemeral: ephemeral, over: connection) {
            var negotiated = $0
            negotiated.peerHeldSession = !answer.lacksContact
            negotiated.isSubscriber = isSubscriber
            try await milestone(.keysReady(negotiated), peer.stadeID)
            return negotiated
        }
    }

    private func check(_ peer: Hello, expected: ExpectedPeer?, stored: PublicIdentity?) async throws {
        guard peer.identity.hasExpectedSizes, peer.ephemeralKey.count == PublicIdentity.handshakeLength,
              peer.ephemeralKemKey.count == PublicIdentity.kemLength
        else { throw await rejection(of: peer, .hsKeySizeBad, .malformedIdentity) }
        guard peer.identity.signing != owner.signing.publicKey else {
            throw await rejection(of: peer, .hsSelfConnected, .connectedToSelf)
        }
        guard try peer.identity.stadeID() == peer.stadeID else { throw await rejection(of: peer, .hsStadeIdMismatch, .identityMismatch) }
        guard expected?.matches(peer) ?? true else { throw await rejection(of: peer, .hsInviteIdentityMismatch, .identityMismatch) }
        guard stored?.isSamePerson(as: peer.identity) ?? true else {
            throw await rejection(of: peer, .hsIdentityKeyMismatch, .identityMismatch)
        }
        guard try peer.transcriptCommitment() == peer.commitment else {
            throw await rejection(of: peer, .hsTranscriptMismatch, .transcriptMismatch)
        }
    }

    private func rejection(of peer: Hello, _ reason: TextKey, _ failure: ProtocolFailure) async -> ProtocolFailure {
        await directory.noteRejection(of: peer.stadeID, reason)
        return failure
    }

    private func admission(of peer: Hello, expected: ExpectedPeer?) async throws -> PeerAdmission {
        if expected != nil { return .granted }
        return try await directory.admission(of: peer.stadeID)
    }

    private func establish(
        with peer: Hello, ephemeral: HandshakeEphemeral, over connection: any PeerConnection,
        settle: (Negotiated) async throws -> Negotiated
    ) async throws -> Negotiated {
        let isAlice = RootKey.isAlice(owner.id, peer.stadeID)
        let ciphertext: Data
        let secret: SecretBytes
        if isAlice {
            let encapsulation = try CoreCrypto.encapsulateMLKEM768(peerPublicKey: peer.ephemeralKemKey)
            ciphertext = encapsulation.ciphertext
            secret = encapsulation.sharedSecret
        } else {
            guard let offer = KemOffer(json: try await receive(.kemOffer, over: connection)) else { throw ProtocolFailure.unexpectedRecord }
            ciphertext = offer.ciphertext
            do {
                secret = try CoreCrypto.decapsulateMLKEM768(privateKey: ephemeral.kem.privateKey, ciphertext: ciphertext)
            } catch {
                await directory.noteRejection(of: peer.stadeID, .hsMlkemDecapFailed)
                throw error
            }
        }
        let root = try RootKey.derive(
            owner: owner,
            peer: HandshakePeer(
                stadeID: peer.stadeID, identity: peer.identity,
                ephemeralKey: peer.ephemeralKey, ephemeralKemKey: peer.ephemeralKemKey
            ),
            ephemeral: ephemeral, ciphertext: ciphertext, sharedSecret: secret
        )
        let negotiated = try await settle(Negotiated(peer: peer, session: .established(rootKey: root, isAlice: isAlice)))
        if isAlice { try await send(WireRecord(type: .kemOffer, payload: KemOffer(ciphertext: ciphertext).json), over: connection) }
        return negotiated
    }

    private func send(_ record: WireRecord, over connection: any PeerConnection) async throws {
        let frame = try record.encoded()
        try await withDeadline(stepLimit) { try await connection.send(frame) }
    }

    private func receive(_ type: RecordType, over connection: any PeerConnection) async throws -> Data {
        guard let frame = try await withDeadline(stepLimit, { try await connection.receive() }) else { throw ProtocolFailure.closed }
        guard let record = WireRecord(frame: frame), record.type == type else { throw ProtocolFailure.unexpectedRecord }
        return record.payload
    }
}

enum AddressSharing {
    private static let localPrefix = "lan://"

    static func isLocal(_ address: String) -> Bool { KotlinText.hasPrefix(address, localPrefix) }

    static func shareable(_ own: [String], with peer: String) -> [String] {
        own.filter { !KotlinText.trimmed($0).isEmpty && (isLocal(peer) || !isLocal($0)) }
    }

    static func merged(_ known: [String], fresh: [String]) -> [String] {
        guard !fresh.isEmpty else { return known }
        return KotlinText.distinct((known + fresh).filter { !isLocal($0) } + fresh.filter(isLocal))
    }
}

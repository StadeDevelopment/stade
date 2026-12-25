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

public protocol HandshakeDirectory: Sendable {
    func storedIdentity(stadeID: String, signingKey: Data) async throws -> PublicIdentity?
    func admitsNewContact(stadeID: String) async throws -> Bool
}

public struct Negotiated: Sendable {
    public enum Session: Sendable {
        case resumed
        case established(rootKey: SecretBytes, isAlice: Bool)
    }

    public let peer: Hello
    public let session: Session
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

    public func negotiate(over connection: any PeerConnection, outbound: Bool, expecting expected: ExpectedPeer?) async throws -> Negotiated {
        let ephemeral = try HandshakeEphemeral.generate()
        defer { ephemeral.erase() }
        var hello = Hello(owner: owner, ephemeral: ephemeral, nonce: try CoreCrypto.randomBytes(32))
        hello.addresses = AddressSharing.shareable(addresses, with: connection.remoteAddress)
        hello.wireProtocol = Hello.currentWireProtocol
        hello.commitment = try hello.transcriptCommitment()
        let greeting = WireRecord(type: .hello, payload: hello.json)

        if outbound { try await send(greeting, over: connection) }
        guard let peer = Hello(json: try await receive(.hello, over: connection)) else { throw ProtocolFailure.unexpectedRecord }
        let stored = try await directory.storedIdentity(stadeID: peer.stadeID, signingKey: peer.identity.signing)
        guard peer.protocolVersion == Hello.currentProtocol else {
            guard let stored, stored.isSamePerson(as: peer.identity), try peer.identity.stadeID() == peer.stadeID else {
                throw ProtocolFailure.notAdmitted
            }
            if !outbound { try await send(greeting, over: connection) }
            throw ProtocolFailure.versionMismatch(peerIsNewer: peer.protocolVersion > Hello.currentProtocol)
        }
        try check(peer, expected: expected, stored: stored)
        if !outbound {
            if stored == nil { try await admit(peer, expected: expected) }
            try await send(greeting, over: connection)
        }

        let message = Authentication.message(
            nonce: peer.nonce, signer: hello.commitment, peer: peer.commitment,
            isStadiumJoin: false, lacksContact: stored == nil, linkBinding: connection.linkBinding
        )
        let authentication = Authentication(stadeID: owner.id, signature: try owner.sign(message), lacksContact: stored == nil)
        try await send(WireRecord(type: .auth, payload: authentication.json), over: connection)
        guard let answer = Authentication(json: try await receive(.auth, over: connection)) else { throw ProtocolFailure.unexpectedRecord }
        guard answer.stadeID == peer.stadeID else { throw ProtocolFailure.identityMismatch }
        let answered = Authentication.message(
            nonce: hello.nonce, signer: peer.commitment, peer: hello.commitment,
            isStadiumJoin: answer.isStadiumJoin, lacksContact: answer.lacksContact, linkBinding: connection.linkBinding
        )
        guard CoreCrypto.verifyEd25519(publicKey: peer.identity.signing, message: answered, signature: answer.signature.ed25519),
              CoreCrypto.verifyMLDSA65(publicKey: peer.identity.dsa, message: answered, signature: answer.signature.dsa)
        else { throw ProtocolFailure.signatureRejected }

        if stored != nil, !answer.lacksContact { return Negotiated(peer: peer, session: .resumed) }
        try await admit(peer, expected: expected)
        return try await establish(with: peer, ephemeral: ephemeral, over: connection)
    }

    private func check(_ peer: Hello, expected: ExpectedPeer?, stored: PublicIdentity?) throws {
        guard peer.identity.hasExpectedSizes, peer.ephemeralKey.count == PublicIdentity.handshakeLength,
              peer.ephemeralKemKey.count == PublicIdentity.kemLength
        else { throw ProtocolFailure.malformedIdentity }
        guard peer.identity.signing != owner.signing.publicKey else { throw ProtocolFailure.connectedToSelf }
        guard try peer.identity.stadeID() == peer.stadeID, expected?.matches(peer) ?? true, stored?.isSamePerson(as: peer.identity) ?? true
        else { throw ProtocolFailure.identityMismatch }
        guard try peer.transcriptCommitment() == peer.commitment else { throw ProtocolFailure.transcriptMismatch }
    }

    private func admit(_ peer: Hello, expected: ExpectedPeer?) async throws {
        if expected != nil { return }
        guard try await directory.admitsNewContact(stadeID: peer.stadeID) else { throw ProtocolFailure.notAdmitted }
    }

    private func establish(with peer: Hello, ephemeral: HandshakeEphemeral, over connection: any PeerConnection) async throws -> Negotiated {
        let isAlice = RootKey.isAlice(owner.id, peer.stadeID)
        let ciphertext: Data
        let secret: SecretBytes
        if isAlice {
            let encapsulation = try CoreCrypto.encapsulateMLKEM768(peerPublicKey: peer.ephemeralKemKey)
            ciphertext = encapsulation.ciphertext
            secret = encapsulation.sharedSecret
            try await send(WireRecord(type: .kemOffer, payload: KemOffer(ciphertext: ciphertext).json), over: connection)
        } else {
            guard let offer = KemOffer(json: try await receive(.kemOffer, over: connection)) else { throw ProtocolFailure.unexpectedRecord }
            ciphertext = offer.ciphertext
            secret = try CoreCrypto.decapsulateMLKEM768(privateKey: ephemeral.kem.privateKey, ciphertext: ciphertext)
        }
        let root = try RootKey.derive(
            owner: owner,
            peer: HandshakePeer(
                stadeID: peer.stadeID, identity: peer.identity,
                ephemeralKey: peer.ephemeralKey, ephemeralKemKey: peer.ephemeralKemKey
            ),
            ephemeral: ephemeral, ciphertext: ciphertext, sharedSecret: secret
        )
        return Negotiated(peer: peer, session: .established(rootKey: root, isAlice: isAlice))
    }

    private func send(_ record: WireRecord, over connection: any PeerConnection) async throws {
        let frame = try record.encoded()
        try await withLimit { try await connection.send(frame) }
    }

    private func receive(_ type: RecordType, over connection: any PeerConnection) async throws -> Data {
        guard let frame = try await withLimit({ try await connection.receive() }) else { throw ProtocolFailure.closed }
        guard let record = WireRecord(frame: frame), record.type == type else { throw ProtocolFailure.unexpectedRecord }
        return record.payload
    }

    private func withLimit<Value: Sendable>(_ operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let limit = stepLimit
        return try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask(operation: operation)
            group.addTask {
                try await Task.sleep(for: limit)
                throw ProtocolFailure.timedOut
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw ProtocolFailure.closed }
            return value
        }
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

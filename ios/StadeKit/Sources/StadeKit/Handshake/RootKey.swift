import Foundation
import StadeCrypto

public struct HandshakeEphemeral: Sendable {
    public let agreement: CoreKeyPair
    public let kem: CoreKeyPair

    public init(agreement: CoreKeyPair, kem: CoreKeyPair) {
        self.agreement = agreement
        self.kem = kem
    }

    public static func generate() throws -> HandshakeEphemeral {
        HandshakeEphemeral(agreement: try CoreCrypto.generateX25519(), kem: try CoreCrypto.generateMLKEM768())
    }

    public func erase() {
        agreement.privateKey.erase()
        kem.privateKey.erase()
    }
}

public struct HandshakePeer: Equatable, Sendable {
    public let stadeID: String
    public let identity: PublicIdentity
    public let ephemeralKey: Data
    public let ephemeralKemKey: Data

    public init(stadeID: String, identity: PublicIdentity, ephemeralKey: Data, ephemeralKemKey: Data) {
        self.stadeID = stadeID
        self.identity = identity
        self.ephemeralKey = ephemeralKey
        self.ephemeralKemKey = ephemeralKemKey
    }
}

public enum RootKey {
    public static func isAlice(_ ownID: String, _ peerID: String) -> Bool {
        Data(ownID.utf8).precedes(Data(peerID.utf8))
    }

    public static func derive(
        owner: LocalIdentity,
        peer: HandshakePeer,
        ephemeral: HandshakeEphemeral,
        ciphertext: Data,
        sharedSecret: SecretBytes
    ) throws -> SecretBytes {
        func agree(_ key: SecretBytes, _ other: Data) throws -> SecretBytes {
            try CoreCrypto.agreeX25519(privateKey: key, peerPublicKey: other)
        }
        let ownIsLow = !isAlice(peer.stadeID, owner.id)
        let own = owner.publicIdentity

        func ordered(_ mine: Data, _ theirs: Data) -> Data { ownIsLow ? mine + theirs : theirs + mine }

        let transcript = [
            Data("stade-pqxdh-v3".utf8),
            ordered(Data(owner.id.utf8), Data(peer.stadeID.utf8)),
            ordered(own.signing, peer.identity.signing),
            ordered(own.handshake, peer.identity.handshake),
            ordered(own.kem, peer.identity.kem),
            ordered(ephemeral.agreement.publicKey, peer.ephemeralKey),
            ordered(ephemeral.kem.publicKey, peer.ephemeralKemKey),
            ciphertext
        ].reduce(into: Data()) { $0.append($1) }

        let staticToEphemeral = try agree(owner.handshake.privateKey, peer.ephemeralKey)
        let ephemeralToStatic = try agree(ephemeral.agreement.privateKey, peer.identity.handshake)
        let secrets = [
            try agree(owner.handshake.privateKey, peer.identity.handshake),
            try agree(ephemeral.agreement.privateKey, peer.ephemeralKey),
            ownIsLow ? staticToEphemeral : ephemeralToStatic,
            ownIsLow ? ephemeralToStatic : staticToEphemeral,
            sharedSecret
        ]
        var material = Data(capacity: secrets.count * 32)
        defer { material.erase() }
        for secret in secrets { try secret.withData { material.append($0) } }
        var root = try CoreCrypto.hkdfBLAKE2b256(
            secret: material,
            salt: CoreCrypto.blake2b256(transcript),
            info: Data("stade-pqxdh-root-v3".utf8),
            length: 32
        )
        return SecretBytes(consuming: &root)
    }
}

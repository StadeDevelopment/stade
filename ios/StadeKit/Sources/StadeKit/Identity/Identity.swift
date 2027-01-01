import Foundation
import StadeCrypto

public struct PublicIdentity: Codable, Equatable, Sendable {
    public static let signingLength = 32
    public static let handshakeLength = 32
    public static let kemLength = 1184
    public static let dsaLength = 1952

    public let signing: Data
    public let handshake: Data
    public let kem: Data
    public let dsa: Data

    public init(signing: Data, handshake: Data, kem: Data, dsa: Data) {
        self.signing = signing
        self.handshake = handshake
        self.kem = kem
        self.dsa = dsa
    }

    public var hasExpectedSizes: Bool {
        signing.count == Self.signingLength && handshake.count == Self.handshakeLength
            && kem.count == Self.kemLength && dsa.count == Self.dsaLength
    }

    public func stadeID() throws -> String {
        try StadeID.derive(signingKey: signing, dsaKey: dsa)
    }

    public func isSamePerson(as other: PublicIdentity) -> Bool {
        signing == other.signing && dsa == other.dsa
    }
}

public struct LocalIdentity: Sendable {
    public let id: String
    public let nickname: String
    public let createdAt: Int64
    public let signing: CoreKeyPair
    public let handshake: CoreKeyPair
    public let kem: CoreKeyPair
    public let dsa: CoreKeyPair

    public init(
        nickname: String,
        createdAt: Int64,
        signing: CoreKeyPair,
        handshake: CoreKeyPair,
        kem: CoreKeyPair,
        dsa: CoreKeyPair
    ) throws {
        id = try StadeID.derive(signingKey: signing.publicKey, dsaKey: dsa.publicKey)
        self.nickname = nickname
        self.createdAt = createdAt
        self.signing = signing
        self.handshake = handshake
        self.kem = kem
        self.dsa = dsa
    }

    public static func generate(nickname: String, createdAt: Int64) throws -> LocalIdentity {
        try LocalIdentity(
            nickname: nickname,
            createdAt: createdAt,
            signing: CoreCrypto.generateEd25519(),
            handshake: CoreCrypto.generateX25519(),
            kem: CoreCrypto.generateMLKEM768(),
            dsa: CoreCrypto.generateMLDSA65()
        )
    }

    public var publicIdentity: PublicIdentity {
        PublicIdentity(signing: signing.publicKey, handshake: handshake.publicKey, kem: kem.publicKey, dsa: dsa.publicKey)
    }

    public func sign(_ message: Data) throws -> DualSignature {
        DualSignature(
            ed25519: try CoreCrypto.signEd25519(privateKey: signing.privateKey, message: message),
            dsa: try CoreCrypto.signMLDSA65(privateKey: dsa.privateKey, publicKey: dsa.publicKey, message: message)
        )
    }

    public func erase() {
        for pair in [signing, handshake, kem, dsa] { pair.privateKey.erase() }
    }
}

public struct DualSignature: Equatable, Sendable {
    public static let ed25519Length = 64
    public static let dsaLength = 3309

    public let ed25519: Data
    public let dsa: Data
}

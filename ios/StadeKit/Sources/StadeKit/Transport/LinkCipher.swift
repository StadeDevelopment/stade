import Foundation
import StadeCrypto

struct LinkCipher {
    static let overhead = 16
    private static let greeting = Data([0xfe, 0x01])
    private static let keyLength = 32
    private static let label = Data("stade-link-v1".utf8)

    let binding: Data
    private let sendKey: SecretBytes
    private let receiveKey: SecretBytes
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    init(own: CoreKeyPair, peerKey: Data) throws {
        guard peerKey.count == Self.keyLength, peerKey != own.publicKey else { throw ProtocolFailure.malformedIdentity }
        let shared = try CoreCrypto.agreeX25519(privateKey: own.privateKey, peerPublicKey: peerKey)
        defer { shared.erase() }
        guard try shared.withData({ $0.count == Self.keyLength && $0.contains { $0 != 0 } }) else { throw ProtocolFailure.malformedIdentity }
        let isLow = own.publicKey.precedes(peerKey)
        let salt = isLow ? own.publicKey + peerKey : peerKey + own.publicKey
        var keys = try shared.withData { try CoreCrypto.hkdfBLAKE2b256(secret: $0, salt: salt, info: Self.label, length: 64) }
        defer { keys.erase() }
        binding = try shared.withData {
            try CoreCrypto.hkdfBLAKE2b256(
                secret: $0, salt: salt, info: Self.label + Data(".channel-binding.v1".utf8), length: Self.keyLength
            )
        }
        let low = SecretBytes(copying: keys.slice(0, Self.keyLength))
        let high = SecretBytes(copying: keys.slice(Self.keyLength, Self.keyLength))
        (sendKey, receiveKey) = isLow ? (low, high) : (high, low)
    }

    static func greetingFrame(_ publicKey: Data) -> Data { greeting + publicKey }

    static func peerKey(from frame: Data) -> Data? {
        guard frame.count == greeting.count + keyLength, frame.starts(with: greeting) else { return nil }
        return frame.from(greeting.count)
    }

    mutating func seal(_ plaintext: Data) throws -> Data {
        defer { sent += 1 }
        return try sendKey.withData {
            try CoreCrypto.sealChaCha20Poly1305(key: $0, nonce: Self.nonce(sent), plaintext: plaintext, associatedData: Data())
        }
    }

    mutating func open(_ ciphertext: Data) throws -> Data? {
        defer { received += 1 }
        return try receiveKey.withData {
            CoreCrypto.openChaCha20Poly1305(key: $0, nonce: Self.nonce(received), ciphertext: ciphertext, associatedData: Data())
        }
    }

    func erase() {
        sendKey.erase()
        receiveKey.erase()
    }

    private static func nonce(_ counter: UInt64) -> Data { Data(count: 4) + counter.bigEndianData }
}

import Foundation
import StadeCrypto

public protocol RatchetKeySource: Sendable {
    func agreementPair() throws -> CoreKeyPair
    func kemPair() throws -> CoreKeyPair
    func encapsulate(to peer: Data) throws -> Encapsulation
}

public struct CoreRatchetKeySource: RatchetKeySource {
    public init() {}
    public func agreementPair() throws -> CoreKeyPair { try CoreCrypto.generateX25519() }
    public func kemPair() throws -> CoreKeyPair { try CoreCrypto.generateMLKEM768() }
    public func encapsulate(to peer: Data) throws -> Encapsulation { try CoreCrypto.encapsulateMLKEM768(peerPublicKey: peer) }
}

public struct RatchetHeader: Equatable, Sendable {
    static let baseLength = 43
    private static let kemKeyLength = PublicIdentity.kemLength
    private static let kemCiphertextLength = 1088

    let ratchetKey: Data
    let previousCounter: Int32
    let counter: Int32
    let kemKey: Data?
    let kemCiphertext: Data?

    init(ratchetKey: Data, previousCounter: Int32, counter: Int32, kemKey: Data?, kemCiphertext: Data?) {
        self.ratchetKey = ratchetKey
        self.previousCounter = previousCounter
        self.counter = counter
        self.kemKey = kemKey
        self.kemCiphertext = kemCiphertext
    }

    init?(_ bytes: Data) {
        var reader = ByteReader(bytes)
        guard reader.take(2) == Data([0, 2]), let flags = reader.unsignedInteger(length: 1),
              let previous = reader.take(4), let current = reader.take(4), let key = reader.take(32)
        else { return nil }
        ratchetKey = key
        previousCounter = Int32(bitPattern: UInt32(previous.unsignedInteger(at: 0, length: 4)))
        counter = Int32(bitPattern: UInt32(current.unsignedInteger(at: 0, length: 4)))
        if flags & 1 != 0 {
            guard let field = reader.take(Self.kemKeyLength) else { return nil }
            kemKey = field
        } else {
            kemKey = nil
        }
        if flags & 2 != 0 {
            guard let field = reader.take(Self.kemCiphertextLength) else { return nil }
            kemCiphertext = field
        } else {
            kemCiphertext = nil
        }
    }

    var encoded: Data {
        let flags: UInt8 = (kemKey == nil ? 0 : 1) | (kemCiphertext == nil ? 0 : 2)
        return .concatenating(
            Data([0, 2, flags]), previousCounter.bigEndianData, counter.bigEndianData,
            ratchetKey, kemKey ?? Data(), kemCiphertext ?? Data()
        )
    }
}

public struct DoubleRatchet: Equatable, Sendable {
    struct SkippedKey: Equatable, Sendable {
        let ratchetKey: Data
        let counter: Int32
        let messageKey: Data
    }

    private static let maximumSkipPerStep = 1000
    private static let maximumStoredSkips = 2000

    var rootKey: Data
    var sendChainKey: Data?
    var receiveChainKey: Data?
    var sendPrivateKey: Data
    var sendPublicKey: Data
    var receivePublicKey: Data?
    var kemPrivateKey: Data
    var kemPublicKey: Data
    var peerKemPublicKey: Data?
    var pendingKemCiphertext: Data?
    var sendCounter: Int32 = 0
    var receiveCounter: Int32 = 0
    var previousSendCounter: Int32 = 0
    var skipped = [SkippedKey]()

    public init(
        rootKey: Data,
        ownAgreement: CoreKeyPair,
        ownKem: CoreKeyPair,
        peerAgreementKey: Data,
        peerKemKey: Data,
        isAlice: Bool,
        keys: some RatchetKeySource = CoreRatchetKeySource()
    ) throws {
        let forward = try Self.expand(rootKey, "stade-dr-a2b", 32)
        let backward = try Self.expand(rootKey, "stade-dr-b2a", 32)
        self.rootKey = rootKey
        sendChainKey = isAlice ? forward : backward
        receiveChainKey = isAlice ? backward : forward
        sendPrivateKey = try ownAgreement.privateKey.withData { $0.from(0) }
        sendPublicKey = ownAgreement.publicKey
        receivePublicKey = peerAgreementKey
        kemPrivateKey = try ownKem.privateKey.withData { $0.from(0) }
        kemPublicKey = ownKem.publicKey
        peerKemPublicKey = peerKemKey
        if isAlice { try sendStep(to: peerAgreementKey, keys: keys) }
    }

    public mutating func encrypt(_ plaintext: Data, associatedData: Data) throws -> Data {
        guard let chain = sendChainKey, sendCounter < Int32.max else { throw ProtocolFailure.sessionUnavailable }
        let (next, messageKey) = try Self.advance(chain)
        let header = RatchetHeader(
            ratchetKey: sendPublicKey,
            previousCounter: previousSendCounter,
            counter: sendCounter,
            kemKey: kemPublicKey.isEmpty ? nil : kemPublicKey,
            kemCiphertext: pendingKemCiphertext
        ).encoded
        let sealed = try CoreCrypto.sealChaCha20Poly1305(
            key: Self.expand(messageKey, "stade-dr-key", 32),
            nonce: Self.expand(messageKey, "stade-dr-nonce", 12),
            plaintext: plaintext,
            associatedData: associatedData + header
        )
        sendChainKey = next
        sendCounter += 1
        return .concatenating(UInt32(header.count).bigEndianData, header, sealed)
    }

    public mutating func decrypt(
        _ frame: Data,
        associatedData: Data,
        keys: some RatchetKeySource = CoreRatchetKeySource()
    ) -> Data? {
        var reader = ByteReader(frame)
        guard let length = reader.unsignedInteger(length: 4), length >= RatchetHeader.baseLength,
              let headerBytes = reader.take(length), let ciphertext = reader.take(reader.remaining),
              let header = RatchetHeader(headerBytes)
        else { return nil }
        let bound = associatedData + headerBytes

        if let index = skipped.firstIndex(where: { $0.counter == header.counter && $0.ratchetKey == header.ratchetKey }) {
            guard let opened = Self.open(ciphertext, with: skipped[index].messageKey, associatedData: bound) else { return nil }
            skipped.remove(at: index)
            return opened
        }
        guard header.ratchetKey != sendPublicKey else { return nil }
        let startsNewStep = receivePublicKey != header.ratchetKey
        guard startsNewStep || header.counter >= receiveCounter else { return nil }

        var candidate = self
        do {
            if startsNewStep {
                if peerKemPublicKey != nil, !kemPrivateKey.isEmpty, header.kemCiphertext == nil { return nil }
                try candidate.skipKeys(until: header.previousCounter)
                try candidate.receiveStep(header, keys: keys)
            }
            try candidate.skipKeys(until: header.counter)
            guard let chain = candidate.receiveChainKey else { return nil }
            let (next, messageKey) = try Self.advance(chain)
            candidate.receiveChainKey = next
            candidate.receiveCounter += 1
            guard let opened = Self.open(ciphertext, with: messageKey, associatedData: bound) else { return nil }
            self = candidate
            return opened
        } catch {
            return nil
        }
    }

    private mutating func skipKeys(until target: Int32) throws {
        guard var chain = receiveChainKey, let peer = receivePublicKey else { return }
        var counter = receiveCounter
        let limit = min(Int(target), Int(counter) + Self.maximumSkipPerStep)
        while Int(counter) < limit {
            let (next, messageKey) = try Self.advance(chain)
            skipped.append(SkippedKey(ratchetKey: peer, counter: counter, messageKey: messageKey))
            chain = next
            counter += 1
        }
        receiveChainKey = chain
        receiveCounter = counter
        if skipped.count > Self.maximumStoredSkips { skipped.removeFirst(skipped.count - Self.maximumStoredSkips) }
    }

    private mutating func receiveStep(_ header: RatchetHeader, keys: some RatchetKeySource) throws {
        let kemSecret = try header.kemCiphertext.map { ciphertext in
            guard !kemPrivateKey.isEmpty else { throw ProtocolFailure.sessionUnavailable }
            return try CoreCrypto.decapsulateMLKEM768(privateKey: SecretBytes(copying: kemPrivateKey), ciphertext: ciphertext)
        }
        previousSendCounter = sendCounter
        sendCounter = 0
        receiveCounter = 0
        receivePublicKey = header.ratchetKey
        if let key = header.kemKey { peerKemPublicKey = key }
        let shared = try CoreCrypto.agreeX25519(privateKey: SecretBytes(copying: sendPrivateKey), peerPublicKey: header.ratchetKey)
        receiveChainKey = try mix(shared, kemSecret)
        try sendStep(to: header.ratchetKey, keys: keys)
    }

    private mutating func sendStep(to peer: Data, keys: some RatchetKeySource) throws {
        let agreement = try keys.agreementPair()
        let kem = try keys.kemPair()
        let encapsulation = try peerKemPublicKey.map { try keys.encapsulate(to: $0) }
        let shared = try CoreCrypto.agreeX25519(privateKey: agreement.privateKey, peerPublicKey: peer)
        sendChainKey = try mix(shared, encapsulation?.sharedSecret)
        sendPrivateKey = try agreement.privateKey.withData { $0.from(0) }
        sendPublicKey = agreement.publicKey
        kemPrivateKey = try kem.privateKey.withData { $0.from(0) }
        kemPublicKey = kem.publicKey
        pendingKemCiphertext = encapsulation?.ciphertext
    }

    private mutating func mix(_ shared: SecretBytes, _ kemSecret: SecretBytes?) throws -> Data {
        var material = try shared.withData { $0.from(0) }
        defer { material.erase() }
        try kemSecret?.withData { material.append($0) }
        let derived = try CoreCrypto.hkdfBLAKE2b256(
            secret: material, salt: rootKey, info: Data("stade-pqdr-step-v2".utf8), length: 64
        )
        rootKey = derived.slice(0, 32)
        return derived.slice(32, 32)
    }

    private static func advance(_ chain: Data) throws -> (chain: Data, message: Data) {
        let derived = try expand(chain, "stade-dr-chain", 64)
        return (derived.slice(0, 32), derived.slice(32, 32))
    }

    private static func expand(_ secret: Data, _ label: String, _ length: Int) throws -> Data {
        try CoreCrypto.hkdfBLAKE2b256(secret: secret, salt: Data(), info: Data(label.utf8), length: length)
    }

    private static func open(_ ciphertext: Data, with messageKey: Data, associatedData: Data) -> Data? {
        guard let key = try? expand(messageKey, "stade-dr-key", 32), let nonce = try? expand(messageKey, "stade-dr-nonce", 12)
        else { return nil }
        return CoreCrypto.openChaCha20Poly1305(key: key, nonce: nonce, ciphertext: ciphertext, associatedData: associatedData)
    }
}

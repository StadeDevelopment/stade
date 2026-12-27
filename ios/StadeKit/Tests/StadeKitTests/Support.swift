import Foundation
import StadeCrypto
@testable import StadeKit

struct Hex: Decodable, Equatable {
    let data: Data

    init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let data = Data(hexadecimal: text) else { throw CryptoFailure.invalidInput }
        self.data = data
    }

    var secret: SecretBytes { SecretBytes(copying: data) }
}

enum Golden {
    static func load<Value: Decodable>(_ name: String, as type: Value.Type = Value.self) throws -> Value {
        let url = Bundle.module.url(forResource: "Golden", withExtension: nil)!.appendingPathComponent(name + ".json")
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
}

struct GoldenIdentity: Decodable {
    let id: String
    let nickname: String
    let signingPublic: Hex
    let signingPrivate: Hex
    let handshakePublic: Hex
    let handshakePrivate: Hex
    let kemPublic: Hex
    let kemPrivate: Hex
    let dsaPublic: Hex
    let dsaPrivate: Hex

    var identity: LocalIdentity {
        get throws {
            try LocalIdentity(
                nickname: nickname, createdAt: 0,
                signing: CoreKeyPair(publicKey: signingPublic.data, privateKey: signingPrivate.secret),
                handshake: CoreKeyPair(publicKey: handshakePublic.data, privateKey: handshakePrivate.secret),
                kem: CoreKeyPair(publicKey: kemPublic.data, privateKey: kemPrivate.secret),
                dsa: CoreKeyPair(publicKey: dsaPublic.data, privateKey: dsaPrivate.secret)
            )
        }
    }
}

struct GoldenSide: Decodable {
    let identity: GoldenIdentity
    let ephemeralPublic: Hex
    let ephemeralPrivate: Hex
    let ephemeralKemPublic: Hex
    let ephemeralKemPrivate: Hex
    let nonce: Hex
    let addresses: [String]
    let reAdd: Bool
    let groupProtocol: Int
    let wireProtocol: Int
    let commitment: Hex
    let hello: String
    let authMessage: Hex
    let auth: String
    let isAlice: Bool

    var ephemeral: HandshakeEphemeral {
        HandshakeEphemeral(
            agreement: CoreKeyPair(publicKey: ephemeralPublic.data, privateKey: ephemeralPrivate.secret),
            kem: CoreKeyPair(publicKey: ephemeralKemPublic.data, privateKey: ephemeralKemPrivate.secret)
        )
    }

    var peer: HandshakePeer {
        get throws {
            HandshakePeer(
                stadeID: identity.id, identity: try identity.identity.publicIdentity,
                ephemeralKey: ephemeralPublic.data, ephemeralKemKey: ephemeralKemPublic.data
            )
        }
    }
}

struct GoldenHandshake: Decodable {
    struct Message: Decodable {
        let id: String
        let timestamp: Int64
        let frame: Hex
        let json: String
        let binary: Hex
        let associatedData: Hex
    }

    struct Record: Decodable {
        let type: UInt8
        let payload: Hex
        let frame: Hex
    }

    let low: GoldenSide
    let high: GoldenSide
    let linkContext: Hex
    let ciphertext: Hex
    let sharedSecret: Hex
    let rootKey: Hex
    let kemOffer: String
    let ack: String
    let ackId: String
    let message: Message
    let records: [Record]
}

final class MemoryDeviceSecret: DeviceSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Data?
    private var count = 0

    var reads: Int { lock.withLock { count } }

    func read() throws -> SecretBytes? {
        lock.withLock {
            count += 1
            return stored.map(SecretBytes.init(copying:))
        }
    }
    func write(_ secret: SecretBytes) throws { try secret.withData { value in lock.withLock { stored = Data(Array(value)) } } }
    func delete() throws { lock.withLock { stored = nil } }
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = 1_766_600_000_000

    var now: Int64 { lock.withLock { value } }
    func advance(seconds: Int64) { lock.withLock { value += seconds * 1000 } }
}

final class FrameQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var frames = [Data]()
    private var waiter: CheckedContinuation<Data?, Never>?
    private var isClosed = false

    func push(_ frame: Data) throws {
        try lock.withLock {
            guard !isClosed else { throw ProtocolFailure.closed }
            guard let waiter else { return frames.append(frame) }
            self.waiter = nil
            waiter.resume(returning: frame)
        }
    }

    func close() {
        lock.withLock {
            isClosed = true
            waiter?.resume(returning: nil)
            waiter = nil
        }
    }

    func pop() async -> Data? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    if !frames.isEmpty {
                        continuation.resume(returning: frames.removeFirst())
                    } else if isClosed || Task.isCancelled {
                        continuation.resume(returning: nil)
                    } else {
                        waiter = continuation
                    }
                }
            }
        } onCancel: {
            lock.withLock {
                waiter?.resume(returning: nil)
                waiter = nil
            }
        }
    }
}

final class LoopbackConnection: PeerConnection, @unchecked Sendable {
    let remoteAddress: String
    let linkBinding: Data?
    private let outgoing: FrameQueue
    private let incoming: FrameQueue
    private let lock = NSLock()
    private var recorded = [Data]()

    private init(address: String, binding: Data?, outgoing: FrameQueue, incoming: FrameQueue) {
        remoteAddress = address
        linkBinding = binding
        self.outgoing = outgoing
        self.incoming = incoming
    }

    static func pair(
        addresses: (String, String) = ("tor://a.onion:5901", "tor://b.onion:5901"), bindings: (Data?, Data?) = (nil, nil)
    ) -> (LoopbackConnection, LoopbackConnection) {
        let left = FrameQueue(), right = FrameQueue()
        return (
            LoopbackConnection(address: addresses.1, binding: bindings.0, outgoing: right, incoming: left),
            LoopbackConnection(address: addresses.0, binding: bindings.1, outgoing: left, incoming: right)
        )
    }

    var sent: [WireRecord] { lock.withLock { recorded.compactMap(WireRecord.init(frame:)) } }

    func send(_ frame: Data) async throws {
        try outgoing.push(frame)
        lock.withLock { recorded.append(frame) }
    }

    func receive() async throws -> Data? { await incoming.pop() }

    func close() async {
        outgoing.close()
        incoming.close()
    }
}

enum SyntheticPin {
    static let current = random(6)
    static let replacement = different(from: [current])
    static let duress = different(from: [current, replacement])
    static let wrong = different(from: [current, replacement, duress])

    static func random(_ length: Int) -> String { String((0..<length).map { _ in "0123456789".randomElement()! }) }

    private static func different(from known: [String]) -> String {
        while true {
            let candidate = random(6)
            if !known.contains(candidate) { return candidate }
        }
    }
}

let fastParameters = Argon2Parameters(memoryKib: 64, iterations: 1, parallelism: 1)

struct TestDevice {
    let directory: URL
    let secret = MemoryDeviceSecret()
    let clock = TestClock()
    let session: StadeSession

    init(_ nickname: String? = nil) async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)
        let clock = clock
        session = try StadeSession(directory: directory, deviceSecret: secret, parameters: fastParameters) { clock.now }
        if let nickname { try await session.create(pin: SyntheticPin.current, nickname: nickname) }
    }

    func reopened() throws -> StadeSession {
        let clock = clock
        return try StadeSession(directory: directory, deviceSecret: secret, parameters: fastParameters) { clock.now }
    }

    var identity: IdentitySummary { get async throws { try await session.snapshot().identity! } }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

func eventually(_ condition: () async throws -> Bool) async rethrows -> Bool {
    for _ in 0..<500 {
        if try await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

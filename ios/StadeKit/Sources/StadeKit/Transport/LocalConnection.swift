import Foundation
import Network
import StadeCrypto

struct FrameSocket: Sendable {
    static let maximumFrame = WireRecord.maximumFrame + LinkCipher.overhead
    private static let chunk = 64 * 1024

    let connection: NWConnection

    func start(on queue: DispatchQueue) async throws {
        let (states, feed) = AsyncStream.makeStream(of: NWConnection.State.self)
        connection.stateUpdateHandler = { state in
            feed.yield(state)
            if case .cancelled = state { feed.finish() }
        }
        connection.start(queue: queue)
        for await state in states {
            switch state {
            case .ready: return
            case .failed, .cancelled: throw TransportFailure.unreachable
            case .waiting(.posix(.ECONNREFUSED)), .waiting(.posix(.EHOSTUNREACH)), .waiting(.posix(.ENETUNREACH)):
                guard !isDenied else { continue }
                throw TransportFailure.unreachable
            default: continue
            }
        }
        throw TransportFailure.unreachable
    }

    var isDenied: Bool { connection.currentPath?.unsatisfiedReason == .localNetworkDenied }

    func send(_ payload: Data) async throws {
        guard !payload.isEmpty, payload.count <= Self.maximumFrame else { throw ProtocolFailure.tooLarge }
        let frame = UInt32(payload.count).bigEndianData + payload
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    func receive() async throws -> Data? {
        guard let header = try await read(4) else { return nil }
        let length = Int(header.unsignedInteger(at: 0, length: 4))
        guard length > 0, length <= Self.maximumFrame else { throw ProtocolFailure.tooLarge }
        var payload = Data(capacity: min(length, Self.chunk))
        while payload.count < length {
            guard let part = try await read(min(Self.chunk, length - payload.count)) else { return nil }
            payload.append(part)
        }
        return payload
    }

    private func read(_ count: Int) async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, any Error>) in
                connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                    if let data, data.count == count {
                        continuation.resume(returning: data)
                    } else if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
        } onCancel: {
            connection.cancel()
        }
    }
}

actor LocalConnection: PeerConnection {
    static let negotiationLimit = Duration.seconds(10)

    nonisolated let remoteAddress: String
    nonisolated let linkBinding: Data?
    private let socket: FrameSocket
    private let onClose: @Sendable () -> Void
    private var cipher: LinkCipher
    private var isClosed = false

    private init(socket: FrameSocket, remoteAddress: String, cipher: LinkCipher, onClose: @escaping @Sendable () -> Void) {
        self.socket = socket
        self.remoteAddress = remoteAddress
        self.cipher = cipher
        self.onClose = onClose
        linkBinding = cipher.binding
    }

    static func negotiate(
        over socket: FrameSocket, remoteAddress: String, onClose: @escaping @Sendable () -> Void = {}
    ) async throws -> LocalConnection {
        do {
            return try await withDeadline(negotiationLimit) {
                let own = try CoreCrypto.generateX25519()
                defer { own.privateKey.erase() }
                try await socket.send(LinkCipher.greetingFrame(own.publicKey))
                guard let answer = try await socket.receive() else { throw ProtocolFailure.closed }
                guard let peerKey = LinkCipher.peerKey(from: answer) else { throw ProtocolFailure.unexpectedRecord }
                return LocalConnection(
                    socket: socket, remoteAddress: remoteAddress, cipher: try LinkCipher(own: own, peerKey: peerKey), onClose: onClose
                )
            }
        } catch {
            socket.connection.cancel()
            onClose()
            throw error
        }
    }

    func send(_ frame: Data) async throws {
        guard !isClosed else { throw ProtocolFailure.closed }
        try await socket.send(cipher.seal(frame))
    }

    func receive() async throws -> Data? {
        guard !isClosed, let sealed = try await socket.receive(), !isClosed else { return nil }
        guard let frame = try cipher.open(sealed) else {
            close()
            return nil
        }
        return frame
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        cipher.erase()
        socket.connection.cancel()
        onClose()
    }
}

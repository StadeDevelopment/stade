import Foundation
import StadeCrypto
import StadeTor

public enum OnionState: Equatable, Sendable {
    case off
    case starting(percent: Int)
    case publishing
    case online
    case suspended
    case failed(OnionProblem)
}

public enum OnionProblem: Equatable, Sendable {
    case clock
    case noNetwork
    case other
}

public protocol OnionNetwork: Sendable {
    func states() async -> AsyncStream<OnionState>
    func start(with key: OnionServiceKey) async throws -> AsyncStream<any PeerConnection>
    func connect(to address: OnionPeerAddress) async throws -> any PeerConnection
    func suspend() async
    func resume() async
    func stop() async
    func erase() async
}

public struct OnionPeerAddress: Hashable, Sendable {
    public static let defaultPort: UInt16 = 5901
    private static let scheme = "tor://"
    private static let suffix = ".onion"

    let label: String
    let port: UInt16

    init(label: String, port: UInt16 = defaultPort) {
        self.label = label
        self.port = port
    }

    init?(_ text: String) {
        let trimmed = KotlinText.trimmed(text).lowercased()
        guard trimmed.hasPrefix(Self.scheme) else { return nil }
        let parts = trimmed.dropFirst(Self.scheme.count).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].hasSuffix(Self.suffix), parts[1].allSatisfy({ ("0"..."9").contains($0) }),
              let port = UInt16(parts[1]), port > 0
        else { return nil }
        let label = String(parts[0].dropLast(Self.suffix.count))
        guard OnionAddress.publicKey(label: label) != nil else { return nil }
        self.init(label: label, port: port)
    }

    public var text: String { "\(Self.scheme)\(label)\(Self.suffix):\(port)" }
}

struct OnionPeerConnection: PeerConnection {
    let connection: TorConnection
    let remoteAddress: String
    var linkBinding: Data? { nil }

    func send(_ frame: Data) async throws { try await connection.send(frame) }
    func receive() async throws -> Data? { await connection.receive() }
    func close() async { connection.close() }
}

public actor OnionTransport: OnionNetwork {
    private static let inbound = "tor://inbound"

    private let directory: URL
    private let runtime: TorRuntime
    private var label: String?

    public init(directory: URL) {
        var policy = TorPolicy()
        policy.dialBudget = .seconds(90)
        self.directory = directory
        runtime = TorRuntime(directory: directory, policy: policy)
    }

    public func states() async -> AsyncStream<OnionState> {
        let updates = await runtime.updates()
        let (states, feed) = AsyncStream.makeStream(of: OnionState.self, bufferingPolicy: .bufferingNewest(1))
        let follower = Task {
            for await status in updates { feed.yield(state(of: status)) }
            feed.finish()
        }
        feed.onTermination = { _ in follower.cancel() }
        return states
    }

    public func start(with key: OnionServiceKey) async throws -> AsyncStream<any PeerConnection> {
        label = key.label
        await runtime.start()
        let service: OnionService
        do {
            service = try await runtime.host(key, port: OnionPeerAddress.defaultPort, maximumFrame: WireRecord.maximumFrame)
        } catch is TorFailure {
            throw TransportFailure.unreachable
        }
        let (connections, feed) = AsyncStream.makeStream(of: (any PeerConnection).self)
        let forwarder = Task {
            for await connection in service.connections {
                if case .enqueued = feed.yield(OnionPeerConnection(connection: connection, remoteAddress: Self.inbound)) { continue }
                connection.close()
            }
            feed.finish()
        }
        feed.onTermination = { _ in forwarder.cancel() }
        return connections
    }

    public func connect(to address: OnionPeerAddress) async throws -> any PeerConnection {
        do {
            let connection = try await runtime.connect(to: address.label, port: address.port, maximumFrame: WireRecord.maximumFrame)
            return OnionPeerConnection(connection: connection, remoteAddress: address.text)
        } catch is TorFailure {
            throw TransportFailure.unreachable
        }
    }

    public func suspend() async { await runtime.suspend() }
    public func resume() async { await runtime.resume() }

    public func stop() async {
        label = nil
        await runtime.stop()
    }

    public func erase() async {
        await stop()
        try? FileManager.default.removeItem(at: directory)
    }

    private func state(of status: TorStatus) -> OnionState {
        switch status.phase {
        case .stopped: .off
        case .starting(let percent): .starting(percent: percent)
        case .ready: label.map(status.publishedServices.contains) == true ? .online : .publishing
        case .suspended: .suspended
        case .failed(.bootstrapStalled(.clockSkew)): .failed(.clock)
        case .failed(.bootstrapStalled): .failed(.noNetwork)
        case .failed: .failed(.other)
        }
    }
}

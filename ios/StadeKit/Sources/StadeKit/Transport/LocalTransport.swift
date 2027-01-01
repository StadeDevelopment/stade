import Foundation
import Network

struct InboundLimiter {
    private static let concurrent = 8
    private static let perWindow = 60
    private static let window = Duration.seconds(60)

    private var recent = [ContinuousClock.Instant]()
    private var active = 0

    mutating func admits(at now: ContinuousClock.Instant = .now) -> Bool {
        recent.removeAll { $0.duration(to: now) >= Self.window }
        guard active < Self.concurrent, recent.count < Self.perWindow else { return false }
        recent.append(now)
        active += 1
        return true
    }

    mutating func release() { active = max(0, active - 1) }
}

public actor LocalTransport: Transport {
    private static let portAttempts: UInt16 = 10
    private static let connectLimit = Duration.seconds(5)

    private let firstPort: UInt16
    private let loopbackOnly: Bool
    private let queue = DispatchQueue(label: "dev.stade.local-network")
    private var listener: NWListener?
    private var port: UInt16?
    private var feed: AsyncStream<any PeerConnection>.Continuation?
    private var limiter = InboundLimiter()

    public init(port: UInt16 = LocalAddress.defaultPort, loopbackOnly: Bool = false) {
        firstPort = port
        self.loopbackOnly = loopbackOnly
    }

    public func start() async throws -> AsyncStream<any PeerConnection> {
        stop()
        let (connections, feed) = AsyncStream.makeStream(of: (any PeerConnection).self)
        for candidate in firstPort..<(firstPort + Self.portAttempts) {
            guard let listener = try? await listen(on: candidate) else { continue }
            guard self.listener == nil, !Task.isCancelled else {
                listener.cancel()
                throw CancellationError()
            }
            self.listener = listener
            self.feed = feed
            port = candidate
            return connections
        }
        throw TransportFailure.noFreePort
    }

    public func stop() {
        listener?.cancel()
        feed?.finish()
        (listener, feed, port) = (nil, nil, nil)
    }

    public func addresses() -> [String] {
        guard let port else { return [] }
        return (loopbackOnly ? ["127.0.0.1"] : LocalAddress.ownHosts()).map { LocalAddress(host: $0, port: port).text }
    }

    public func hosts() -> AsyncStream<[String]> {
        guard !loopbackOnly else { return AsyncStream { $0.yield(["127.0.0.1"]) } }
        let queue = queue
        return AsyncStream { feed in
            let monitor = NWPathMonitor(prohibitedInterfaceTypes: [.cellular])
            monitor.pathUpdateHandler = { feed.yield($0.status == .satisfied ? LocalAddress.ownHosts() : []) }
            feed.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: queue)
        }
    }

    public func connect(to address: String) async throws -> any PeerConnection {
        guard let address = LocalAddress(address), let port = NWEndpoint.Port(rawValue: address.port) else {
            throw TransportFailure.invalidAddress
        }
        let connection = NWConnection(host: NWEndpoint.Host(address.host), port: port, using: Self.parameters())
        let socket = FrameSocket(connection: connection), queue = queue
        do {
            try await withDeadline(Self.connectLimit) {
                try await withTaskCancellationHandler { try await socket.start(on: queue) } onCancel: { connection.cancel() }
            }
        } catch {
            let denied = socket.isDenied
            connection.cancel()
            throw denied ? TransportFailure.permissionDenied : TransportFailure.unreachable
        }
        return try await LocalConnection.negotiate(over: socket, remoteAddress: address.text)
    }

    private func listen(on port: UInt16) async throws -> NWListener {
        let parameters = Self.parameters()
        guard let endpoint = NWEndpoint.Port(rawValue: port) else { throw TransportFailure.noFreePort }
        let listener: NWListener
        if loopbackOnly {
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpoint)
            listener = try NWListener(using: parameters)
        } else {
            listener = try NWListener(using: parameters, on: endpoint)
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            Task { await self.admit(connection, from: listener) }
        }
        let (states, feed) = AsyncStream.makeStream(of: NWListener.State.self)
        listener.stateUpdateHandler = { feed.yield($0) }
        listener.start(queue: queue)
        for await state in states {
            switch state {
            case .ready: return listener
            case .failed, .cancelled, .waiting:
                listener.cancel()
                throw TransportFailure.noFreePort
            default: continue
            }
        }
        throw TransportFailure.noFreePort
    }

    private func admit(_ connection: NWConnection, from source: NWListener) async {
        guard let feed, source === listener, case .hostPort(let host, let port) = connection.endpoint,
              LocalAddress.isLocal(Self.text(of: host)), limiter.admits()
        else { return connection.cancel() }
        let release: @Sendable () -> Void = { [weak self] in Task { await self?.release() } }
        let socket = FrameSocket(connection: connection), queue = queue
        do {
            try await withDeadline(Self.connectLimit) {
                try await withTaskCancellationHandler { try await socket.start(on: queue) } onCancel: { connection.cancel() }
            }
        } catch {
            connection.cancel()
            return release()
        }
        let address = LocalAddress(host: Self.text(of: host), port: port.rawValue).text
        guard let accepted = try? await LocalConnection.negotiate(over: socket, remoteAddress: address, onClose: release) else { return }
        if case .enqueued = feed.yield(accepted) { return }
        await accepted.close()
    }

    private func release() { limiter.release() }

    private static func text(of host: NWEndpoint.Host) -> String {
        String("\(host)".split(separator: "%").first ?? "")
    }

    private static func parameters() -> NWParameters {
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        options.enableKeepalive = true
        let parameters = NWParameters(tls: nil, tcp: options)
        parameters.prohibitedInterfaceTypes = [.cellular]
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        return parameters
    }
}

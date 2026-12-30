import Foundation
import StadeTor

public struct OnionLinkPolicy: Sendable {
    public var retry = Duration.seconds(30)
    public var reconnect = Duration.seconds(1)
    public var check = Duration.seconds(5)

    public init() {}
}

public actor OnionLink {
    private let session: StadeSession
    private let network: any OnionNetwork
    private let policy: OnionLinkPolicy
    private var limiter = InboundLimiter()
    private var dials = [String: Task<Void, Never>]()
    private var pauses = [String: ContinuousClock.Instant]()
    private var ownAddress: OnionPeerAddress?
    private var canDial = false
    private var tries = [String: Int]()
    private var onAttempt: @Sendable (String, DialAttempt) async -> Void = { _, _ in }

    public init(session: StadeSession, network: any OnionNetwork, policy: OnionLinkPolicy = OnionLinkPolicy()) {
        self.session = session
        self.network = network
        self.policy = policy
    }

    public func run(
        onAttempt: @escaping @Sendable (String, DialAttempt) async -> Void = { _, _ in },
        onState: @escaping @Sendable (OnionState) async -> Void
    ) async {
        self.onAttempt = onAttempt
        guard let key = try? await session.onionKey() else { return await onState(.failed(.other)) }
        defer { key.erase() }
        ownAddress = OnionPeerAddress(label: key.label)
        let states = await network.states()
        let network = network
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await state in states {
                    guard !Task.isCancelled else { return }
                    await self.follow(state)
                    await onState(state)
                }
            }
            group.addTask {
                guard let incoming = try? await network.start(with: key) else { return }
                for await connection in incoming { await self.accept(connection) }
            }
            group.addTask { await self.dialRepeatedly() }
            await group.waitForAll()
        }
        for dial in dials.values { dial.cancel() }
        dials = [:]
        pauses = [:]
        canDial = false
    }

    public func retry(_ contactID: String) async {
        pauses[contactID] = nil
        tries[contactID] = nil
        guard canDial, let peer = try? await session.onionPeers().first(where: { $0.expected.stadeID == contactID }) else { return }
        dial(peer)
    }

    private func follow(_ state: OnionState) {
        canDial = state == .online || state == .publishing
    }

    private func accept(_ connection: any PeerConnection) async {
        guard limiter.admits() else { return await connection.close() }
        let own = [ownAddress].compactMap { $0?.text }
        Task {
            try? await session.serve(connection, outbound: false, addresses: own)
            limiter.release()
        }
    }

    private func dialRepeatedly() async {
        while !Task.isCancelled {
            if canDial, let waiting = try? await session.onionPeers() { waiting.forEach(dial) }
            try? await Task.sleep(for: policy.check)
        }
    }

    private func dial(_ peer: OnionPeer) {
        let id = peer.expected.stadeID
        guard !Task.isCancelled, dials[id] == nil, pauses[id].map({ $0 <= .now }) ?? true else { return }
        let own = ownAddress
        dials[id] = Task {
            var pause = policy.retry
            for address in peer.addresses where address != own {
                guard !Task.isCancelled else { break }
                let number = (tries[id] ?? 0) + 1
                tries[id] = number
                await onAttempt(id, DialAttempt(address: address.text, status: .trying, number: number))
                guard let connection = try? await network.connect(to: address) else {
                    if !Task.isCancelled { await onAttempt(id, DialAttempt(address: address.text, status: .unreachable, number: number)) }
                    continue
                }
                guard !Task.isCancelled else {
                    await connection.close()
                    break
                }
                await onAttempt(id, DialAttempt(address: address.text, status: .verifying, number: number))
                let (connected, feed) = AsyncStream.makeStream(of: Void.self)
                try? await session.serve(connection, outbound: true, expecting: peer.expected, addresses: [own].compactMap { $0?.text }) { [onAttempt] in
                    feed.yield()
                    Task { await onAttempt(id, DialAttempt(address: address.text, status: .connected, number: number)) }
                }
                feed.finish()
                if await connected.contains(where: { _ in true }) {
                    pause = policy.reconnect
                    tries[id] = nil
                    break
                }
                if !Task.isCancelled { await onAttempt(id, DialAttempt(address: address.text, status: .refused, number: number)) }
            }
            guard !Task.isCancelled else { return }
            dials[id] = nil
            pauses[id] = .now + pause
        }
    }
}

public struct OnionPeer: Sendable {
    let expected: ExpectedPeer
    let addresses: [OnionPeerAddress]
}

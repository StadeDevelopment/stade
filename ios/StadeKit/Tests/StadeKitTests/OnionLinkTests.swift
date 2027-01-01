import Foundation
import StadeCrypto
import StadeTor
import Testing
@testable import StadeKit

actor OnionTestNet {
    private var services = [String: AsyncStream<any PeerConnection>.Continuation]()
    private(set) var dialed = [String]()

    func attach(_ label: String) -> AsyncStream<any PeerConnection> {
        let (connections, feed) = AsyncStream.makeStream(of: (any PeerConnection).self)
        services[label] = feed
        return connections
    }

    func detach(_ label: String) { services.removeValue(forKey: label)?.finish() }

    func dial(_ address: OnionPeerAddress) throws -> any PeerConnection {
        dialed.append(address.text)
        guard let service = services[address.label] else { throw TransportFailure.unreachable }
        let (near, far) = LoopbackConnection.pair(addresses: ("tor://inbound", address.text))
        service.yield(far)
        return near
    }
}

actor TestOnionNetwork: OnionNetwork {
    private let net: OnionTestNet
    private var label: String?
    private var feed: AsyncStream<OnionState>.Continuation?
    private var latest = OnionState.off

    init(_ net: OnionTestNet) { self.net = net }

    func show(_ state: OnionState) {
        latest = state
        feed?.yield(state)
    }

    func states() async -> AsyncStream<OnionState> {
        let (states, feed) = AsyncStream.makeStream(of: OnionState.self, bufferingPolicy: .bufferingNewest(1))
        self.feed = feed
        feed.yield(latest)
        return states
    }

    func start(with key: OnionServiceKey) async throws -> AsyncStream<any PeerConnection> {
        label = key.label
        return await net.attach(key.label)
    }

    func connect(to address: OnionPeerAddress) async throws -> any PeerConnection { try await net.dial(address) }
    func suspend() async { show(.suspended) }
    func resume() async { show(.online) }
    func stop() async {
        if let label { await net.detach(label) }
        show(.off)
    }
    func erase() async { await stop() }
}

@Suite("Onion link")
struct OnionLinkTests {
    private var fast: OnionLinkPolicy {
        var policy = OnionLinkPolicy()
        policy.retry = .milliseconds(100)
        policy.reconnect = .milliseconds(10)
        policy.check = .milliseconds(10)
        return policy
    }

    @Test func addressesAreParsedStrictly() throws {
        let key = try OnionServiceKey.generate()
        let address = OnionPeerAddress(label: key.label)
        #expect(OnionPeerAddress(address.text) == address)
        #expect(OnionPeerAddress(address.text.uppercased()) == address)
        let host = key.label + ".onion"
        let damaged = (key.label.first == "a" ? "b" : "a") + key.label.dropFirst() + ".onion"
        for text in [
            host + ":5901", "lan://" + host + ":5901", "tor://" + host, "tor://\(host):0", "tor://\(host):65536", "tor://\(host):+1",
            "tor://www.\(host):5901", "tor://example.org:5901", "tor://\(damaged):5901", "tor://192.168.1.2:5901", "tor://"
        ] {
            #expect(OnionPeerAddress(text) == nil, "\(text)")
        }
    }

    @Test func onionKeySurvivesLockingAndTravelsWithTheBackup() async throws {
        let device = try await TestDevice("Ayşe"), fresh = try await TestDevice(), other = try await TestDevice("Bora")
        let backup = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { device.remove(); fresh.remove(); other.remove(); try? FileManager.default.removeItem(at: backup) }
        let address = try await device.session.onionAddress()
        #expect(try await other.session.onionAddress() != address)
        await device.session.lock()
        await #expect(throws: VaultFailure.locked) { try await device.session.onionKey() }
        let reopened = try device.reopened()
        #expect(try await reopened.unlock(pin: SyntheticPin.current) == .success)
        #expect(try await reopened.onionAddress() == address)
        let label = Data(address.label.utf8)
        for name in try FileManager.default.contentsOfDirectory(atPath: device.directory.path) {
            let file = device.directory.appendingPathComponent(name)
            guard let contents = try? Data(contentsOf: file) else { continue }
            #expect(contents.range(of: label) == nil)
        }
        let phrase = UUID().uuidString
        #expect(try await reopened.exportBackup(to: backup, passphrase: phrase, pin: SyntheticPin.current) == .success)
        try await fresh.session.restoreBackup(from: backup, passphrase: phrase, pin: SyntheticPin.replacement)
        #expect(try await fresh.session.onionAddress() == address)
    }

    @Test func contactsAreReachedAndMessagesArriveOverTheOnionService() async throws {
        let net = OnionTestNet()
        let left = try await TestDevice("Ayşe"), right = try await TestDevice("Bora")
        defer { left.remove(); right.remove() }
        let near = TestOnionNetwork(net), far = TestOnionNetwork(net)
        let rightAddress = try await right.session.onionAddress().text
        let peer = try await left.session.accept(
            right.session.invitation(addresses: ["lan://127.0.0.1:47999", rightAddress]), alias: ""
        ).contactID
        try await right.session.openInvitationWindow()
        try await left.session.send("written before the connection", to: peer)
        let links = [(left, near), (right, far)].map { device, network in
            let link = OnionLink(session: device.session, network: network, policy: fast)
            return Task { await link.run { _ in } }
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await net.dialed.isEmpty)
        await far.show(.online)
        await near.show(.online)
        let owner = try await left.identity.stadeID
        #expect(try await eventually { try await right.session.messages(with: owner).count == 1 })
        #expect(try await eventually { try await left.session.messages(with: peer).first?.state == .delivered })
        #expect(await net.dialed.allSatisfy { $0.hasPrefix("tor://") })
        let leftAddress = try await left.session.onionAddress().text
        let known = try await right.session.onionPeersIncludingConnected()
        #expect(known == [leftAddress])

        await left.session.disconnect()
        #expect(try await eventually { try await left.session.contact(peer)?.isConnected == true })
        try await right.session.send("after the return", to: owner)
        #expect(try await eventually { try await left.session.messages(with: peer).count == 2 })

        await near.suspend()
        await far.suspend()
        try await Task.sleep(for: .milliseconds(100))
        let before = await net.dialed.count
        await left.session.disconnect()
        try await Task.sleep(for: .milliseconds(300))
        #expect(await net.dialed.count <= before + 1)
        for link in links { link.cancel() }
        await near.stop()
        await far.stop()
        for link in links { await link.value }
    }

    @Test func aContactDeletedDuringTheHandshakeStaysDeleted() async throws {
        let left = try await TestDevice("Ayşe"), right = try await TestDevice("Bora")
        defer { left.remove(); right.remove() }
        let peer = try await left.session.accept(right.session.invitation(), alias: "").contactID
        try await right.session.openInvitationWindow()
        let expected = try await left.session.expectedPeer(peer)
        let (near, far) = LoopbackConnection.pair()
        try await left.session.removeContact(peer)
        let answer = Task { try? await right.session.serve(far, outbound: false) }
        await #expect(throws: ProtocolFailure.notAdmitted) { try await left.session.serve(near, outbound: true, expecting: expected) }
        #expect(try await left.session.contact(peer) == nil)
        await answer.value
    }

    @Test func stoppedTorNeverDials() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let transport = OnionTransport(directory: directory)
        let key = try OnionServiceKey.generate()
        await #expect(throws: TransportFailure.unreachable) { try await transport.connect(to: OnionPeerAddress(label: key.label)) }
    }

    @Test func turningLocalConnectionsOffKeepsOnionLinks() async throws {
        let left = try await TestDevice("Ayşe"), right = try await TestDevice("Bora")
        defer { left.remove(); right.remove() }
        let peer = try await left.session.accept(right.session.invitation(), alias: "").contactID
        try await right.session.openInvitationWindow()
        let (near, far) = LoopbackConnection.pair()
        let served = [Task { try? await left.session.serve(near, outbound: true) }, Task { try? await right.session.serve(far, outbound: false) }]
        #expect(try await eventually { try await left.session.contact(peer)?.isConnected == true })
        await left.session.disconnect(localOnly: true)
        #expect(try await left.session.contact(peer)?.isConnected == true)
        await left.session.disconnect()
        #expect(try await left.session.contact(peer)?.isConnected == false)
        for task in served { await task.value }
    }
}

private extension StadeSession {
    func onionPeersIncludingConnected() throws -> [String] { try stored().contacts().flatMap(\.addresses) }
}

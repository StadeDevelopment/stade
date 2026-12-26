import Foundation
import StadeKit
import StadeTor
import Testing
@testable import Stade

actor StagedOnionNetwork: OnionNetwork {
    private var feed: AsyncStream<OnionState>.Continuation?
    private var service: AsyncStream<any PeerConnection>.Continuation?
    private(set) var calls = [String]()

    func show(_ state: OnionState) { feed?.yield(state) }

    func states() async -> AsyncStream<OnionState> {
        let (states, feed) = AsyncStream.makeStream(of: OnionState.self, bufferingPolicy: .bufferingNewest(1))
        self.feed = feed
        return states
    }

    func start(with key: OnionServiceKey) async throws -> AsyncStream<any PeerConnection> {
        calls.append("start")
        let (connections, service) = AsyncStream.makeStream(of: (any PeerConnection).self)
        self.service = service
        return connections
    }

    func connect(to address: OnionPeerAddress) async throws -> any PeerConnection { throw TransportFailure.unreachable }

    func suspend() async {
        calls.append("suspend")
        show(.suspended)
    }

    func resume() async {
        calls.append("resume")
        show(.online)
    }

    func stop() async {
        calls.append("stop")
        service?.finish()
    }

    func erase() async { calls.append("erase") }
}

@MainActor
@Suite("Tor in the app", .serialized)
struct TorTests {
    private func device(_ onion: any OnionNetwork) -> (model: AppModel, pins: SyntheticPins) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)
        let model = AppModel(
            directory: { directory }, deviceSecret: MemoryDeviceSecret(), biometrics: MemoryBiometricVault(), onion: onion,
            defaults: UserDefaults(suiteName: "stade-tests-" + UUID().uuidString)!, clock: ManualClock().clock
        )
        model.language = .english
        return (model, SyntheticPins())
    }

    private func soon(_ limit: Duration = .seconds(10), _ condition: () async -> Bool) async -> Bool {
        let end = ContinuousClock.now + limit
        while ContinuousClock.now < end {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @Test func torFollowsTheLockAndTheBackground() async throws {
        let onion = StagedOnionNetwork()
        let (model, pins) = device(onion)
        await model.open()
        #expect(model.onionState == .off && model.onionAddress == nil)
        await model.create(pin: pins.current, nickname: "Alice")
        let address = try #require(model.onionAddress)
        #expect(await soon { await onion.calls == ["start"] })
        guard case .success(let invitation) = Invitation.parse(await model.makeInvitation()) else {
            Issue.record("the invitation cannot be read")
            return
        }
        #expect(invitation.addresses == [address])
        await onion.show(.starting(percent: 40))
        #expect(await soon { model.torStatus == "Connecting to Tor… 40%" })
        await onion.show(.online)
        #expect(await soon { model.torStatus == "Ready" })
        await model.perform { try await $0.update { $0.autoLockSeconds = 300 } }
        model.enterBackground()
        #expect(await soon { model.onionState == .suspended })
        model.enterForeground()
        #expect(await soon { model.onionState == .online })
        model.lockNow()
        #expect(model.onionState == .off && model.onionAddress == nil)
        #expect(await soon { await onion.calls == ["start", "suspend", "resume", "stop", "stop"] })
        #expect(await soon { model.stage == .locked })
        await model.unlock(pin: pins.current)
        #expect(model.onionAddress == address)
        #expect(await soon { await onion.calls.last == "start" })
        await model.wipe()
        #expect(await soon { await onion.calls.last == "erase" })
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STADE_TOR_ROLE"] != nil))
    func messagesTravelBetweenTwoDevicesOverTor() async throws {
        let environment = ProcessInfo.processInfo.environment
        let isHost = environment["STADE_TOR_ROLE"] == "host"
        let shared = URL(fileURLWithPath: try #require(environment["STADE_TOR_SHARED"]))
        let tor = FileManager.default.temporaryDirectory.appendingPathComponent("tor-" + UUID().uuidString)
        let name = isHost ? "Host" : "Guest", start = ContinuousClock.now
        func report(_ step: String) { print("LIVE \(name) \(step): \(start.duration(to: .now).components.seconds) s") }
        let (model, pins) = device(OnionTransport(directory: tor))
        await model.open()
        await model.create(pin: pins.current, nickname: name)
        await model.perform { try await $0.update { $0.autoLockSeconds = 900 } }
        try #require(await soon(.seconds(300)) { model.onionState == .online })
        report("online")
        let file = shared.appendingPathComponent("invitation")
        if isHost {
            await model.perform { try await $0.openInvitationWindow() }
            try Data(await model.makeInvitation().utf8).write(to: file, options: .atomic)
        } else {
            try #require(await soon(.seconds(300)) { FileManager.default.fileExists(atPath: file.path) })
            #expect(await model.accept(try String(contentsOf: file, encoding: .utf8), alias: "") == .added("Host"))
        }
        #expect(model.localNetwork == .off)
        try #require(await soon(.seconds(400)) { model.snapshot.chats.first?.isConnected == true })
        report("connected")
        let peer = try #require(model.snapshot.chats.first?.id)
        func arrived(_ text: String) async -> Bool {
            let messages = await model.perform { try await $0.messages(with: peer) } ?? []
            return messages.contains { $0.state == .received && $0.content.content == text }
        }
        func delivered(_ text: String) async -> Bool {
            let messages = await model.perform { try await $0.messages(with: peer) } ?? []
            return messages.contains { $0.state == .delivered && $0.content.content == text }
        }
        #expect(await model.send("first from \(name)", to: peer) == nil)
        try #require(await soon(.seconds(120)) { await arrived("first from \(isHost ? "Guest" : "Host")") })
        try #require(await soon(.seconds(120)) { await delivered("first from \(name)") })
        report("first messages")
        if isHost {
            model.enterBackground()
            try #require(await soon(.seconds(30)) { model.onionState == .suspended && model.snapshot.chats.first?.isConnected == false })
            #expect(await model.send("written in the background", to: peer) == nil)
            try await Task.sleep(for: .seconds(10))
            #expect(await !delivered("written in the background"))
            model.enterForeground()
            try #require(await soon(.seconds(300)) { await delivered("written in the background") })
            report("delivery after return")
        } else {
            try #require(await soon(.seconds(400)) { await arrived("written in the background") })
            report("arrival after return")
            try await Task.sleep(for: .seconds(5))
        }
        await model.wipe()
        #expect(await soon(.seconds(30)) { !FileManager.default.fileExists(atPath: tor.path) })
    }
}

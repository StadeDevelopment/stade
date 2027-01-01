import Foundation
import StadeCrypto
import StadeKit
import StadeSecurity
import Testing
@testable import Stade

final class ManualPause: @unchecked Sendable {
    private let lock = NSLock()
    private var asked = [Duration]()
    private var sleepers = [UUID: CheckedContinuation<Void, any Error>]()

    var durations: [Duration] { lock.withLock { asked } }
    var sleeping: Int { lock.withLock { sleepers.count } }

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    asked.append(duration)
                    sleepers[id] = continuation
                }
                if Task.isCancelled { take(id)?.resume(throwing: CancellationError()) }
            }
        } onCancel: { take(id)?.resume(throwing: CancellationError()) }
    }

    func pass() {
        let woken = lock.withLock {
            defer { sleepers = [:] }
            return Array(sleepers.values)
        }
        for sleeper in woken { sleeper.resume() }
    }

    private func take(_ id: UUID) -> CheckedContinuation<Void, any Error>? { lock.withLock { sleepers.removeValue(forKey: id) } }
}

actor CountingTransport: Transport {
    private let real: LocalTransport?
    private var feed: AsyncStream<any PeerConnection>.Continuation?
    private var paths: AsyncStream<[String]>.Continuation?
    private var held = [CheckedContinuation<Void, Never>]()
    private var holds = false
    private var active = 0
    private(set) var dialled = [String]()
    private(set) var most = 0

    init(real: LocalTransport? = nil) { self.real = real }

    var waiting: Int { held.count }

    func start() async throws -> AsyncStream<any PeerConnection> {
        if let real { return try await real.start() }
        let (stream, feed) = AsyncStream.makeStream(of: (any PeerConnection).self)
        self.feed = feed
        return stream
    }

    func stop() async {
        await real?.stop()
        feed?.finish()
    }

    func addresses() async -> [String] { await real?.addresses() ?? ["lan://192.168.1.2:47999"] }

    func hosts() async -> AsyncStream<[String]> {
        let (stream, feed) = AsyncStream.makeStream(of: [String].self)
        paths = feed
        feed.yield(["192.168.1.2"])
        return stream
    }

    func move(to hosts: [String]) { paths?.yield(hosts) }
    func hold() { holds = true }

    func letGo() {
        holds = false
        held.forEach { $0.resume() }
        held = []
    }

    func connect(to address: String) async throws -> any PeerConnection {
        dialled.append(address)
        active += 1
        most = max(most, active)
        defer { active -= 1 }
        if holds { await withCheckedContinuation { held.append($0) } }
        guard let real else { throw TransportFailure.unreachable }
        return try await real.connect(to: address)
    }
}

@MainActor
@Suite("Dialling known contacts again", .serialized)
struct LocalDialerTests {
    struct Phone {
        let model: AppModel
        let network: CountingTransport
        let pause = ManualPause()
        let pins = SyntheticPins()

        @MainActor init(_ name: String, port: UInt16? = nil) async {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)
            network = CountingTransport(real: port.map { LocalTransport(port: $0, loopbackOnly: true) })
            model = AppModel(
                directory: { directory }, deviceSecret: MemoryDeviceSecret(), biometrics: MemoryBiometricVault(), network: network,
                defaults: UserDefaults(suiteName: "stade-tests-" + UUID().uuidString)!, clock: ManualClock().clock, pause: pause.sleep
            )
            await model.open()
            await model.create(pin: pins.current, nickname: name)
        }

        @MainActor func know(_ addresses: [String]) async throws -> String {
            let owner = try LocalIdentity.generate(nickname: "Mira", createdAt: 0)
            _ = await model.accept(try Invitation.create(owner: owner, addresses: addresses), alias: "")
            return owner.id
        }
    }

    private static let away = "lan://192.168.1.9:47999"

    private func soon(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<500 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func seconds(_ values: [Int64]) -> [Duration] { values.map { .seconds($0) } }

    @Test func aContactThatIsAwayIsDialledEveryHalfMinute() async throws {
        let phone = await Phone("Alice")
        _ = try await phone.know([Self.away, "tor://" + String(repeating: "a", count: 56) + ":47999"])
        await phone.model.allowLocalConnections(true)
        for count in 1...4 {
            #expect(await soon { phone.pause.durations.count == count })
            #expect(await phone.network.dialled == Array(repeating: Self.away, count: count))
            phone.pause.pass()
        }
        #expect(phone.pause.durations.prefix(4) == seconds([30, 30, 30, 30])[...])
        await phone.model.wipe()
        #expect(await soon { phone.pause.sleeping == 0 })
    }

    @Test func nothingIsDialledWhileLockedAwayOrWithoutANetwork() async throws {
        let phone = await Phone("Alice"), model = phone.model
        _ = try await phone.know([Self.away])
        #expect(await phone.network.dialled.isEmpty)
        await model.allowLocalConnections(true)
        #expect(await soon { phone.pause.sleeping == 1 })
        phone.pause.pass()
        #expect(await soon { phone.pause.durations == seconds([30, 30]) })
        await phone.network.move(to: [])
        #expect(await soon { phone.pause.sleeping == 0 })
        #expect(await phone.network.dialled.count == 2)
        await phone.network.move(to: ["192.168.1.2"])
        #expect(await soon { phone.pause.durations == seconds([30, 30, 30]) })
        await model.perform { try await $0.update { $0.autoLockSeconds = 300 } }
        model.enterBackground()
        #expect(await soon { phone.pause.sleeping == 0 })
        #expect(await phone.network.dialled.count == 3)
        model.enterForeground()
        #expect(await soon { phone.pause.durations == seconds([30, 30, 30, 30]) })
        model.lockNow()
        #expect(await soon { model.stage == .locked && phone.pause.sleeping == 0 })
        #expect(await phone.network.dialled.count == 4)
        await model.unlock(pin: phone.pins.current)
        #expect(await soon { phone.pause.durations == seconds([30, 30, 30, 30, 30]) })
        await model.allowLocalConnections(false)
        #expect(await soon { phone.pause.sleeping == 0 })
        #expect(await phone.network.dialled.count == 5)
        await model.wipe()
    }

    @Test func tryingAgainDialsAtOnceWithoutASecondDial() async throws {
        let phone = await Phone("Alice"), model = phone.model
        let id = try await phone.know([Self.away])
        await model.allowLocalConnections(true)
        #expect(await soon { phone.pause.sleeping == 1 })
        phone.pause.pass()
        #expect(await soon { phone.pause.durations == seconds([30, 30]) })
        await phone.network.hold()
        await model.retryConnection(id)
        #expect(await soon { await phone.network.waiting == 1 })
        await model.retryConnection(id)
        await phone.network.move(to: [])
        await phone.network.move(to: ["192.168.1.2"])
        await model.retryConnection(id)
        #expect(await phone.network.waiting == 1)
        await phone.network.letGo()
        #expect(await soon { phone.pause.sleeping == 1 })
        #expect(phone.pause.durations == seconds([30, 30, 30]))
        #expect(await phone.network.most == 1)
        await model.wipe()
    }

    @Test func aContactWithoutALocalAddressNeedsNoTimer() async throws {
        let phone = await Phone("Alice"), model = phone.model
        let id = try await phone.know([])
        _ = try await phone.know([Self.away])
        await model.allowLocalConnections(true)
        #expect(await soon { phone.pause.sleeping == 1 })
        await model.retryConnection(id)
        await model.perform { try await $0.rename(id, to: "Selin") }
        #expect(phone.pause.durations == seconds([30]))
        #expect(await phone.network.dialled == [Self.away])
        await model.wipe()
    }

    @Test func aContactIsReachedLaterAndAgainAfterTheConnectionEnds() async throws {
        let alice = await Phone("Alice", port: 47_710), bob = await Phone("Bob", port: 47_720)
        await bob.model.allowLocalConnections(true)
        #expect(await soon { !bob.model.localAddresses.isEmpty })
        #expect(await alice.model.accept(await bob.model.makeInvitation(), alias: "") == .added("Bob"))
        await bob.model.allowLocalConnections(false)
        await alice.model.allowLocalConnections(true)
        #expect(await soon { alice.pause.durations == seconds([30]) })
        await bob.model.allowLocalConnections(true)
        #expect(await soon { !bob.model.localAddresses.isEmpty })
        await bob.model.perform { try await $0.openInvitationWindow() }
        #expect(alice.model.snapshot.chats.first?.isConnected == false)
        alice.pause.pass()
        #expect(await soon { alice.model.snapshot.chats.first?.isConnected == true && bob.model.snapshot.chats.first?.isConnected == true })
        #expect(await soon { alice.pause.sleeping == 0 && bob.pause.sleeping == 0 })
        #expect(await alice.network.dialled.count == 2)
        #expect(await bob.network.dialled.isEmpty)
        bob.model.lockNow()
        #expect(await soon { alice.pause.durations == seconds([30, 5]) })
        alice.pause.pass()
        #expect(await soon { alice.pause.durations == seconds([30, 5, 30]) })
        await bob.model.unlock(pin: bob.pins.current)
        #expect(await soon { alice.model.snapshot.chats.first?.isConnected == true && alice.pause.sleeping == 0 })
        let dialled = await alice.network.dialled.count
        #expect(await alice.network.most == 1)
        #expect(dialled == 3)
        await alice.model.wipe()
        await bob.model.wipe()
    }
}

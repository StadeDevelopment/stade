import Foundation
import Testing
@testable import StadeKit

private final class StuckConnection: PeerConnection, @unchecked Sendable {
    private let inner: LoopbackConnection
    private let lock = NSLock()
    private var waiting = [CheckedContinuation<Void, Never>]()
    private var isReleased = false
    private var closes = 0

    init(_ inner: LoopbackConnection) { self.inner = inner }

    var remoteAddress: String { inner.remoteAddress }
    var linkBinding: Data? { inner.linkBinding }
    var isClosing: Bool { lock.withLock { closes > 0 } }

    func send(_ frame: Data) async throws { try await inner.send(frame) }
    func receive() async throws -> Data? { try await inner.receive() }

    func close() async {
        await withCheckedContinuation { continuation in
            let passes = lock.withLock {
                closes += 1
                if !isReleased { waiting.append(continuation) }
                return isReleased
            }
            if passes { continuation.resume() }
        }
        await inner.close()
    }

    func release() {
        let released = lock.withLock {
            isReleased = true
            defer { waiting = [] }
            return waiting
        }
        for continuation in released { continuation.resume() }
    }
}

@Suite("Wipe order")
struct WipeOrderTests {
    @Test func theKeysAreGoneBeforeAnyLinkIsClosed() async throws {
        let left = try await TestDevice("Ayşe"), right = try await TestDevice("Bora")
        defer { left.remove(); right.remove() }
        let peer = try await left.session.accept(right.session.invitation(), alias: "").contactID
        _ = try await right.session.accept(left.session.invitation(), alias: "")
        let (near, far) = LoopbackConnection.pair()
        let stuck = StuckConnection(near)
        defer { stuck.release() }
        let one = Task { try? await left.session.serve(stuck, outbound: true) }
        let two = Task { try? await right.session.serve(far, outbound: false) }
        #expect(try await eventually { try await left.session.contact(peer)?.isConnected == true })

        let wiping = Task { await left.session.wipe() }
        #expect(await eventually { stuck.isClosing })
        #expect(try left.secret.read() == nil)
        #expect(!FileManager.default.fileExists(atPath: left.directory.appendingPathComponent(PinVault.fileName).path))
        #expect(!FileManager.default.fileExists(atPath: left.directory.appendingPathComponent(RecordStore.fileName).path))
        let restarted = try left.reopened()
        #expect(await restarted.presence == .absent)
        await #expect(throws: (any Error).self) { try await restarted.unlock(pin: SyntheticPin.current) }

        stuck.release()
        #expect(await wiping.value)
        await right.session.disconnect()
        _ = await (one.value, two.value)
    }

    @Test func aStoreLeftWithoutKeysDoesNotBlockANewStart() async throws {
        let device = try await TestDevice("Ayşe")
        defer { device.remove() }
        let old = try await device.identity
        await device.session.lock()
        let store = device.directory.appendingPathComponent(RecordStore.fileName)
        let leftover = try Data(contentsOf: store)
        #expect(await device.session.wipe())
        try leftover.write(to: store)
        try Data([1]).write(to: device.directory.appendingPathComponent(RecordStore.fileName + "-journal"))
        let restarted = try device.reopened()
        #expect(await restarted.presence == .absent)
        try await restarted.create(pin: SyntheticPin.replacement, nickname: "Yeni")
        let identity = try #require(try await restarted.snapshot().identity)
        #expect(identity.nickname == "Yeni" && identity.stadeID != old.stadeID)
        await restarted.lock()
        #expect(try await restarted.unlock(pin: SyntheticPin.replacement) == .success)
    }
}

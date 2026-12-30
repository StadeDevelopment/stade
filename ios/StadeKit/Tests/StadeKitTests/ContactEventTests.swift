import Foundation
import StadeCrypto
import Testing
@testable import StadeKit

@Suite("Contact events")
struct ContactEventTests {
    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var events = [SessionEvent]()
        private var task: Task<Void, Never>?

        init(_ session: StadeSession) {
            task = Task { for await event in session.events { self.lock.withLock { self.events.append(event) } } }
        }

        var all: [SessionEvent] { lock.withLock { events } }
        func stop() { task?.cancel() }
    }

    @Test func bothSidesReportANewAndAResumedConnection() async throws {
        let circle = try await Circle(["Ayşe", "Bora"])
        defer { circle.remove() }
        let heard = Heard(circle[0]), other = Heard(circle[1])
        try await circle.befriend(0, 1)
        #expect(await eventually { heard.all == [.contactConnected(id: circle.ids[1], isNew: true)] })
        #expect(await eventually { other.all == [.contactConnected(id: circle.ids[0], isNew: true)] })
        await circle.disconnectAll()
        try await circle.connect(1, 0)
        #expect(await eventually { heard.all.last == .contactConnected(id: circle.ids[1], isNew: false) && heard.all.count == 2 })
        await circle.finish()
        heard.stop()
        other.stop()
    }

    @Test func aMessageFromAnotherSessionIsReported() async throws {
        let circle = try await Circle(["Ayşe", "Bora"])
        defer { circle.remove() }
        try await circle.befriend(0, 1)
        let heard = Heard(circle[1]), peer = circle.ids[1]
        #expect(try await eventually { try await circle[0].pendingRecords(with: peer) == 0 })
        try await circle[0].edit {
            let contact = try #require(try $0.contact(peer))
            var ratchet = try #require(try $0.ratchet(for: contact))
            ratchet.sendChainKey = Data(repeating: 1, count: 32)
            try $0.save(ratchet, for: peer)
        }
        try await circle[0].send("unreadable", to: peer)
        #expect(await eventually { heard.all.contains(.decryptFailed(id: circle.ids[0])) })
        #expect(try await circle[1].messages(with: circle.ids[0]).isEmpty)
        await circle.finish()
        heard.stop()
    }

    @Test func aRefusedReturnIsReportedWithTheReason() async throws {
        let circle = try await Circle(["Ayşe", "Bora"])
        defer { circle.remove() }
        try await circle.befriend(0, 1)
        let peer = circle.ids[1]
        #expect(try await eventually { try await circle[0].look { try $0.contact(peer)?.isUnproven == false } })
        await circle.disconnectAll()
        try await circle[1].removeContact(circle.ids[0])
        _ = try await circle[1].accept(circle[0].invitation(), alias: "")
        try await circle[0].closeInvitationWindow()
        let heard = Heard(circle[0])
        let (dialer, listener) = try await circle.dial(1, 0)
        await #expect(throws: ProtocolFailure.notAdmitted) { try await listener.value }
        _ = await dialer.result
        #expect(await eventually { heard.all.contains(.handshakeRejected(id: circle.ids[1], reason: .hsNoOpenInvite)) })
        await circle.finish()
        heard.stop()
    }

    @Test func anUnexpectedPersonIsReported() async throws {
        let circle = try await Circle(["Ayşe", "Bora", "Can"])
        defer { circle.remove() }
        _ = try await circle[0].accept(circle[1].invitation(), alias: "")
        _ = try await circle[2].accept(circle[0].invitation(), alias: "")
        let heard = Heard(circle[0]), expected = try await circle[0].expectedPeer(circle.ids[1])
        let (near, far) = LoopbackConnection.pair()
        let one = Task { try await circle[0].serve(near, outbound: true, expecting: expected) }
        let two = Task { try await circle[2].serve(far, outbound: false) }
        await #expect(throws: ProtocolFailure.identityMismatch) { try await one.value }
        _ = await two.result
        #expect(await eventually { heard.all == [.handshakeRejected(id: circle.ids[2], reason: .hsInviteIdentityMismatch)] })
        await circle.finish()
        heard.stop()
    }
}

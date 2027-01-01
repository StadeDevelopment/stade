import Foundation
import Testing
@testable import StadeKit

final class StalledConnection: PeerConnection, @unchecked Sendable {
    private let wire: LoopbackConnection
    private let lock = NSLock()
    private var isHeld = false
    private var waiting = 0

    init(_ wire: LoopbackConnection) { self.wire = wire }

    var remoteAddress: String { wire.remoteAddress }
    var linkBinding: Data? { wire.linkBinding }
    var waitingCount: Int { lock.withLock { waiting } }

    func hold(_ held: Bool) { lock.withLock { isHeld = held } }

    func send(_ frame: Data) async throws {
        lock.withLock { waiting += 1 }
        while lock.withLock({ isHeld }) { try await Task.sleep(for: .milliseconds(5)) }
        lock.withLock { waiting -= 1 }
        try await wire.send(frame)
    }

    func receive() async throws -> Data? { try await wire.receive() }
    func close() async {
        hold(false)
        await wire.close()
    }
}

final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

@Suite("Sending")
struct SendingTests {
    private struct Rooms {
        let device: TestDevice
        let contact: String
        let group: String
        let stadium: String

        init() async throws {
            device = try await TestDevice("Alice")
            let bob = try await TestDevice("Bob")
            defer { bob.remove() }
            contact = try await device.session.accept(bob.session.invitation(), alias: "").contactID
            group = try await device.session.createGroup(named: "Synthetic")
            stadium = try await device.session.createStadium(named: "Synthetic")
            for room in [contact, group, stadium] { try await device.session.saveDraft("caption", in: room) }
        }

        func contents() async throws -> [[MessageBody]] {
            [
                try await device.session.messages(with: contact).map(\.content), try await device.session.groupMessages(group).map(\.content),
                try await device.session.stadiumMessages(stadium).map(\.content)
            ]
        }

        func times() async throws -> [[Int64]] {
            [
                try await device.session.messages(with: contact).map(\.timestamp), try await device.session.groupMessages(group).map(\.timestamp),
                try await device.session.stadiumMessages(stadium).map(\.timestamp)
            ]
        }

        func drafts() async throws -> [String] {
            var drafts = [String]()
            for room in [contact, group, stadium] { drafts.append(try await device.session.draft(in: room)) }
            return drafts
        }

        func send(_ parts: [OutgoingContent], clearingDraft: Bool) async -> [MessageFailure?] {
            let session = device.session
            return [
                await failure { try await session.send(parts, to: contact, clearingDraft: clearingDraft) },
                await failure { try await session.send(parts, toGroup: group, clearingDraft: clearingDraft) },
                await failure { try await session.post(parts, toStadium: stadium, clearingDraft: clearingDraft) }
            ]
        }

        private func failure(_ body: () async throws -> Void) async -> MessageFailure? {
            do {
                try await body()
                return nil
            } catch {
                return error as? MessageFailure ?? .unknownMessage
            }
        }
    }

    @Test func everyPartIsStoredInOrderTogetherWithTheDraft() async throws {
        let rooms = try await Rooms()
        defer { rooms.device.remove() }
        let parts = [try OutgoingContent.text("one"), try .sticker(Data([1])), try .sticker(Data([2])), try .text("two")]
        #expect(await rooms.send(parts, clearingDraft: false) == [nil, nil, nil])
        #expect(try await rooms.drafts() == ["caption", "caption", "caption"])
        for contents in try await rooms.contents() { #expect(contents.map(\.content) == parts.map(\.body)) }
        for times in try await rooms.times() { #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 }) }
        #expect(await rooms.send(parts, clearingDraft: true) == [nil, nil, nil])
        #expect(try await rooms.drafts() == ["", "", ""])
        for contents in try await rooms.contents() { #expect(contents.count == 8) }
    }

    @Test func nothingIsStoredWhenOnePartFails() async throws {
        let rooms = try await Rooms()
        defer { rooms.device.remove() }
        let tooLong = try OutgoingContent.text(String(repeating: "x", count: StadeSession.waitingLimit + 1))
        let failures = await rooms.send([try .text("one"), tooLong], clearingDraft: true)
        #expect(failures[0] == .tooLong)
        #expect(try await rooms.device.session.messages(with: rooms.contact).isEmpty)
        #expect(try await rooms.device.session.draft(in: rooms.contact) == "caption")
        #expect(failures[1] == .tooLong)
        #expect(try await rooms.device.session.groupMessages(rooms.group).isEmpty)
        #expect(try await rooms.device.session.draft(in: rooms.group) == "caption")
        #expect(failures[2] == .tooLong)
        #expect(try await rooms.device.session.stadiumMessages(rooms.stadium).isEmpty)
        #expect(try await rooms.device.session.draft(in: rooms.stadium) == "caption")
        #expect(await rooms.send([], clearingDraft: true) == [.empty, .empty, .empty])
    }

    @Test func aMessageIsShownBeforeASlowConnectionTakesIt() async throws {
        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob")
        defer { alice.remove(); bob.remove() }
        let bobID = try await alice.session.accept(bob.session.invitation(), alias: "").contactID
        let aliceID = try await bob.session.accept(alice.session.invitation(), alias: "").contactID
        let wires = LoopbackConnection.pair(), slow = StalledConnection(wires.0)
        let links = [
            Task { try await alice.session.serve(slow, outbound: true) }, Task { try await bob.session.serve(wires.1, outbound: false) }
        ]
        #expect(try await eventually {
            let first = try await alice.session.contact(bobID)?.isConnected, second = try await bob.session.contact(aliceID)?.isConnected
            return first == true && second == true
        })
        #expect(try await eventually { try await alice.session.pendingRecords(with: bobID) == 0 })
        let changes = Tally(), finished = Tally()
        let watching = Task { for await _ in alice.session.changes { changes.add() } }
        try await Task.sleep(for: .milliseconds(100))
        let before = changes.value
        slow.hold(true)
        let sending = Task {
            try await alice.session.send("hello", to: bobID)
            finished.add()
        }
        #expect(await eventually { slow.waitingCount > 0 })
        #expect(await eventually { finished.value == 1 })
        #expect(await eventually { changes.value > before })
        #expect(try await alice.session.messages(with: bobID).map(\.body) == ["hello"])
        slow.hold(false)
        try await sending.value
        #expect(try await eventually { try await bob.session.messages(with: aliceID).map(\.body) == ["hello"] })
        watching.cancel()
        await slow.close()
        for link in links { _ = await link.result }
    }
}

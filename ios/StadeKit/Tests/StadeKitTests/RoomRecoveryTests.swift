import Foundation
import StadeCrypto
import StadeStorage
import Testing
@testable import StadeKit

private struct Unacknowledging: PeerConnection {
    let inner: LoopbackConnection

    var remoteAddress: String { inner.remoteAddress }
    var linkBinding: Data? { inner.linkBinding }
    func receive() async throws -> Data? { try await inner.receive() }
    func close() async { await inner.close() }

    func send(_ frame: Data) async throws {
        if WireRecord(frame: frame)?.type == .acknowledgement { throw ProtocolFailure.closed }
        try await inner.send(frame)
    }
}

private extension TestDevice {
    func script(_ sql: String) throws {
        let database = try SQLiteDatabase(path: directory.appendingPathComponent(RecordStore.fileName).path)
        try database.executeScript(sql)
        try database.close()
    }

    func refusing<Value>(_ change: String, of kind: RecordKind, _ body: () async throws -> Value) async throws -> Value {
        let row = change == "DELETE" ? "OLD" : "NEW"
        try script("CREATE TRIGGER refused BEFORE \(change) ON record WHEN \(row).kind = \(kind.rawValue) BEGIN SELECT RAISE(ABORT, 'refused'); END;")
        let value = try await body()
        try script("DROP TRIGGER refused;")
        return value
    }
}

@Suite("Rooms after interruptions")
struct RoomRecoveryTests {
    private let largest = Data(repeating: 0xa5, count: OutgoingContent.maximumBytes)

    private func forgetSession(_ circle: Circle, _ index: Int, with other: Int) async throws {
        let id = circle.ids[other]
        try await circle[index].edit { storage in
            var contact = try #require(try storage.contact(id))
            contact.hasSession = false
            try storage.save(contact)
        }
    }

    @Test func aMemberWithoutASessionDoesNotHoldUpALargeMessage() async throws {
        let circle = try await Circle(["Owner", "Present", "Absent"])
        try await circle.befriend(0, 1)
        try await circle.befriend(0, 2)
        let group = try await circle.group(0, [1, 2])
        let stadium = try await circle[0].createStadium(named: "Saha")
        let code = try await circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion])
        for index in [1, 2] {
            _ = try await circle[index].joinStadium(code)
            #expect(try await eventually { try await circle[index].stadium(stadium) != nil })
        }
        await circle.disconnectAll()
        try await forgetSession(circle, 0, with: 2)
        try await circle.connect(0, 1)
        try await circle[0].send(.video(largest), toGroup: group)
        try await circle[0].post(.video(largest), toStadium: stadium)
        #expect(try await eventually { try await circle[1].groupMessages(group).count == 1 })
        #expect(try await eventually { try await circle[1].stadiumMessages(stadium).count == 1 })
        try await circle.connect(2, 0)
        #expect(try await eventually { try await circle[2].groupMessages(group).count == 1 })
        #expect(try await eventually { try await circle[2].stadiumMessages(stadium).count == 1 })
        await circle.finish()
    }

    @Test func twoInvitationsFromOneCreatorBothWork() async throws {
        let circle = try await Circle(["Creator", "Guest"])
        try await circle.befriend(0, 1)
        await circle.disconnectAll()
        var groups = [String](), stadiums = [String]()
        for name in ["bir", "iki", "üç"] {
            groups.append(try await circle[0].createGroup(named: name, inviting: [circle.ids[1]]))
            let stadium = try await circle[0].createStadium(named: name)
            _ = try await circle[1].joinStadium(circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion]))
            stadiums.append(stadium)
        }
        #expect(try await circle[1].snapshot().pendingJoins.count == 3)
        try await circle.connect(0, 1)
        for group in groups { #expect(try await eventually { try await circle.members(1, group) == Set(circle.ids) }) }
        for stadium in stadiums { #expect(try await eventually { try await circle[1].stadium(stadium) != nil }) }
        #expect(try await circle[1].snapshot().pendingJoins.isEmpty)
        await circle.finish()
    }

    @Test func aCancelledJoinIsNeverSent() async throws {
        let circle = try await Circle(["Creator", "Guest"])
        try await circle.befriend(0, 1)
        await circle.disconnectAll()
        let group = try await circle[0].createGroup(named: "Grup"), stadium = try await circle[0].createStadium(named: "Saha")
        _ = try await circle[1].joinGroup(circle[0].groupInvitation(group))
        _ = try await circle[1].joinStadium(circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion]))
        for join in try await circle[1].snapshot().pendingJoins { try await circle[1].cancelJoin(join) }
        try await circle.connect(0, 1)
        try await circle[1].send("sonra", to: circle.ids[0])
        #expect(try await eventually { try await circle[0].messages(with: circle.ids[1]).count == 1 })
        #expect(try await circle.members(0, group) == [circle.ids[0]])
        #expect(try await circle[0].group(group)?.epoch == 0)
        #expect(try await circle[0].stadium(stadium)?.subscriberCount == 0)
        #expect(try await circle[1].snapshot().chats.count == 1)
        await circle.finish()
    }

    @Test func aJoinCancelledTooLateIsUndoneForEveryone() async throws {
        let circle = try await Circle(["Creator", "Guest", "Member"])
        try await circle.befriend(0, 1)
        try await circle.befriend(0, 2)
        let group = try await circle.group(0, [2]), stadium = try await circle[0].createStadium(named: "Saha")
        await circle.disconnectAll()
        let code = try await circle[0].groupInvitation(group)
        _ = try await circle[1].joinGroup(code)
        _ = try await circle[1].joinStadium(circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion]))
        let creator = circle.ids[0], guest = circle.ids[1]
        for parcel in try await circle[1].look({ try $0.parcels(to: creator) }) {
            try await circle[0].inject(parcel.body, id: parcel.messageID, from: guest)
        }
        #expect(try await circle.members(0, group).contains(guest))
        #expect(try await circle[0].stadium(stadium)?.subscriberCount == 1)
        for join in try await circle[1].snapshot().pendingJoins { try await circle[1].cancelJoin(join) }
        try await circle.connect(0, 2)
        #expect(try await eventually { try await circle.members(2, group).contains(guest) })
        try await circle.connect(0, 1)
        for index in [0, 2] { #expect(try await eventually { try await !circle.members(index, group).contains(guest) }) }
        #expect(try await eventually { try await circle[0].stadium(stadium)?.subscriberCount == 0 })
        #expect(try await circle[1].group(group) == nil)
        #expect(try await circle[1].stadium(stadium) == nil)
        _ = try await circle[1].joinGroup(code)
        for index in 0..<3 { #expect(try await eventually { try await circle.members(index, group) == Set(circle.ids) }) }
        await circle.finish()
    }

    @Test func aRestoredDeviceRemembersAppliedFrames() async throws {
        let circle = try await Circle(["Owner", "Writer", "Relay"])
        try await circle.befriend(0, 1)
        try await circle.befriend(0, 2)
        let group = try await circle.group(0, [1, 2]), relay = circle.ids[2], writer = circle.ids[1], owner = circle.ids[0]
        await circle.disconnectAll()
        let frame = try await circle[1].look {
            try GroupFrame.signed(by: $0.owner, groupID: group, messageID: "deleted", timestamp: 1, needsRelay: [owner], payload: "silindi").encoded
        }
        try await circle[0].inject(frame, id: "deleted", from: writer)
        #expect(try await circle.texts(0, group) == ["silindi"])
        try await circle[0].deleteGroupMessages(["deleted"], inGroup: group)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stadeios")
        let fresh = try await TestDevice()
        defer { fresh.remove(); try? FileManager.default.removeItem(at: file) }
        #expect(try await circle[0].exportBackup(to: file, passphrase: "synthetic passphrase", pin: SyntheticPin.current) == .success)
        try await fresh.session.restoreBackup(from: file, passphrase: "synthetic passphrase", pin: SyntheticPin.current)
        try await fresh.session.inject(frame, id: "deleted", from: relay)
        #expect(try await fresh.session.groupMessages(group).isEmpty)
        await fresh.session.lock()
        await circle.finish()
    }

    @Test func aContactAddedAgainMayCallWithTheWindowClosed() async throws {
        let circle = try await Circle(["User", "Returning"])
        try await circle.befriend(0, 1)
        try await circle[1].removeContact(circle.ids[0])
        await circle.disconnectAll()
        try await circle[0].closeInvitationWindow()
        _ = try await circle[0].accept(circle[1].invitation(), alias: "")
        _ = try await circle[1].accept(circle[0].invitation(), alias: "")
        try await circle.connect(1, 0)
        await circle.finish()
    }

    @Test func joiningWhileConnectedLeavesNoStandingAdmission() async throws {
        let circle = try await Circle(["Creator", "Guest"])
        try await circle.befriend(0, 1)
        let creator = circle.ids[0], stadium = try await circle[0].createStadium(named: "Saha")
        _ = try await circle[1].joinStadium(circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion]))
        _ = try await circle[1].accept(circle[0].invitation(), alias: "")
        #expect(try await eventually { try await circle[1].stadium(stadium) != nil })
        #expect(try await circle[1].admission(of: creator) == .refused)
        await circle.finish()
    }

    @Test func anAcknowledgementIsAppliedCompletelyOrNotAtAll() async throws {
        let circle = try await Circle(["Sender", "Receiver"])
        try await circle.befriend(0, 1)
        await circle.disconnectAll()
        let peer = circle.ids[1]
        try await circle[0].send("teslim", to: peer)
        try await circle.devices[0].refusing("UPDATE", of: .message) {
            let (dialer, listener) = try await circle.dial(0, 1)
            _ = await (dialer.result, listener.result)
            #expect(try await circle[0].look { try $0.outgoing(to: peer).count } == 1)
        }
        #expect(try await circle[0].messages(with: peer).first?.state == .sealed)
        try await circle.connect(0, 1)
        #expect(try await eventually { try await circle[0].messages(with: peer).first?.state == .delivered })
        #expect(try await circle[1].messages(with: circle.ids[0]).count == 1)
        await circle.finish()
    }

    @Test func aContactIsForgottenOnlyTogetherWithItsRemoval() async throws {
        let circle = try await Circle(["User", "Peer"])
        try await circle.befriend(0, 1)
        await circle.disconnectAll()
        let peer = circle.ids[1]
        try await circle.devices[0].refusing("DELETE", of: .contact) {
            await #expect(throws: (any Error).self) { try await circle[0].removeContact(peer) }
        }
        #expect(try await circle[0].look { try $0.forgotten.isEmpty })
        try await circle.connect(0, 1)
        try await circle[0].removeContact(peer)
        #expect(try await circle[0].look { try $0.forgotten == [peer] && $0.contact(peer) == nil })
        await circle.finish()
    }

    @Test func aRelayDoesNotWaitForTheAcknowledgement() async throws {
        let circle = try await Circle(["Hub", "Left", "Right"])
        try await circle.befriend(0, 1)
        try await circle.befriend(0, 2)
        let group = try await circle.group(0, [1, 2])
        await circle.disconnectAll()
        try await circle.connect(0, 2)
        try await circle[1].send("aktar", toGroup: group)
        let (near, far) = LoopbackConnection.pair()
        let left = circle[1], hub = circle[0], expected = try await left.expectedPeer(circle.ids[0])
        let one = Task { try await left.serve(near, outbound: true, expecting: expected) }
        let two = Task { try await hub.serve(Unacknowledging(inner: far), outbound: false) }
        #expect(try await eventually { try await circle.texts(2, group) == ["aktar"] })
        _ = await (one.result, two.result)
        #expect(try await circle[1].groupMessages(group).first?.deliveredCount == 0)
        await circle.finish()
    }

    @Test func aListThatCouldNotBeStoredIsSentOnTheNextConnection() async throws {
        let circle = try await Circle(["Creator", "Member", "Other"])
        try await circle.befriend(0, 1)
        try await circle.befriend(0, 2)
        let group = try await circle.group(0, [1, 2]), other = circle.ids[2]
        await circle.disconnectAll()
        try await circle[1].edit { try $0.removeMember(other, of: group) }
        try await circle.devices[0].refusing("INSERT", of: .parcel) {
            let (dialer, listener) = try await circle.dial(0, 1)
            _ = await dialer.result
            _ = await listener.result
        }
        #expect(try await circle.members(1, group).count == 2)
        try await circle.connect(0, 1)
        #expect(try await eventually { try await circle.members(1, group) == Set(circle.ids) })
        await circle.finish()
    }

    @Test func aGroupMessageThatCouldNotBeStoredIsNotLost() async throws {
        let circle = try await Circle(["Writer", "Reader"])
        try await circle.befriend(0, 1)
        let group = try await circle.group(0, [1])
        await circle.disconnectAll()
        try await circle.devices[0].refusing("INSERT", of: .parcel) {
            await #expect(throws: (any Error).self) { try await circle[0].send("yarım", toGroup: group) }
        }
        #expect(try await circle.texts(0, group).isEmpty)
        try await circle[0].send("bütün", toGroup: group)
        try await circle.devices[1].refusing("INSERT", of: .groupMessage) {
            let (dialer, listener) = try await circle.dial(0, 1)
            _ = await dialer.result
            _ = await listener.result
        }
        #expect(try await circle.texts(1, group).isEmpty)
        #expect(try await circle[0].groupMessages(group).first?.deliveredCount == 0)
        try await circle.connect(0, 1)
        #expect(try await eventually { try await circle.texts(1, group) == ["bütün"] })
        #expect(try await eventually { try await circle[0].groupMessages(group).first?.deliveredCount == 1 })
        await circle.finish()
    }
}

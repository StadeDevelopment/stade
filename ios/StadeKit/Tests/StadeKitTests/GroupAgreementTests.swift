import Foundation
import StadeCrypto
import Testing
@testable import StadeKit

@Suite("Groups that agree with every member")
struct GroupAgreementTests {
    private static let typed = [
        "STADE_IMG_V1:x", "STADE_TYP_V1:1", "STADE_PRF_V1:x", "STADE_VTG_V1:x", "STADE_RPL_V1:1:ab", "STDJ:a:b", "STDX:a", "CTUP:",
        "GRPR:a", "\u{2}GRPK:a:b", "\u{2}R:x", "\u{2}K:x", "\u{2}L:", "\u{2}D:x"
    ]

    private func roster(_ circle: Circle, _ group: String, epoch: Int64, listing members: [Int]) async throws -> String {
        let listed = Set(members.map { circle.ids[$0] })
        return try await circle[0].look { storage in
            let entries = try storage.members(of: group).filter { listed.contains($0.id) }.compactMap(\.entry)
            return try GroupRoster.signed(by: storage.owner, groupID: group, epoch: epoch, name: "x", entries: entries).encoded
        }
    }

    @Test func aListWithTheSameEpochOnlyAdds() async throws {
        let circle = try await Circle(["Owner", "Member", "Late"])
        for pair in [(0, 1), (0, 2), (1, 2)] { try await circle.befriend(pair.0, pair.1) }
        let group = try await circle.group(0, [1, 2])
        await circle.disconnectAll()
        let owner = circle.ids[0], late = circle.ids[2]
        let epoch = try #require(try await circle[1].group(group)).epoch
        try await circle[1].inject(roster(circle, group, epoch: epoch, listing: [0, 1]), from: owner)
        #expect(try await circle.members(1, group) == Set(circle.ids))
        #expect(try await circle[1].look { try $0.removals(in: group).isEmpty })
        try await circle[1].edit { try $0.removeMember(late, of: group) }
        try await circle[1].inject(roster(circle, group, epoch: epoch, listing: [0, 1, 2]), from: owner)
        #expect(try await circle.members(1, group) == Set(circle.ids))
        try await circle[1].inject(roster(circle, group, epoch: epoch + 1, listing: [0, 1]), from: owner)
        #expect(try await circle.members(1, group) == Set(circle.ids.prefix(2)))
        await circle.finish()
    }

    @Test func anInvitationCountsOnlyFromTheCreator() async throws {
        let circle = try await Circle(["Creator", "Forwarder", "Guest"])
        for pair in [(0, 1), (0, 2), (1, 2)] { try await circle.befriend(pair.0, pair.1) }
        await circle.disconnectAll()
        let group = try await circle[0].createGroup(named: "Grup"), genuine = try await circle[0].groupInvitation(group)
        let creator = circle.ids[0], forwarder = circle.ids[1]
        let altered = RoomInvitation(id: group, name: "Sahte", token: "synthetic", creatorID: creator).groupCode
        try await circle[2].inject(GroupWire.invite + altered, from: forwarder)
        #expect(try await circle[2].snapshot().pendingJoins.isEmpty)
        #expect(try await circle[2].look { try $0.parcels(to: forwarder).allSatisfy { !$0.body.hasPrefix(GroupWire.join) } })
        try await circle[2].inject(GroupWire.invite + genuine, from: creator)
        try await circle[2].inject(GroupWire.invite + altered, from: forwarder)
        #expect(try await circle[2].snapshot().pendingJoins.map(\.name) == ["Grup"])
        try await circle.connect(0, 2)
        #expect(try await eventually { try await circle.members(2, group) == [creator, circle.ids[2]] })
        await circle.finish()
    }

    @Test func theCreatorAnnouncesADeparture() async throws {
        let circle = try await Circle(["Creator", "Stays", "Leaves"])
        try await circle.befriend(0, 1)
        try await circle.befriend(0, 2)
        let group = try await circle.group(0, [1, 2])
        await circle.disconnectAll()
        let leaver = circle.ids[2], before = try #require(try await circle[0].group(group)).epoch
        let frame = try await circle[2].look {
            try GroupFrame.signed(by: $0.owner, groupID: group, messageID: "l", timestamp: 1, needsRelay: [], payload: GroupPayload.leave.encoded).encoded
        }
        try await circle[0].inject(frame, id: "l", from: leaver)
        #expect(try await circle.members(0, group) == Set(circle.ids.prefix(2)))
        #expect(try await circle[0].group(group)?.epoch == before + 3)
        try await circle.connect(0, 1)
        #expect(try await eventually { try await circle.members(1, group) == Set(circle.ids.prefix(2)) })
        #expect(try await circle[1].group(group)?.epoch == before + 3)
        await circle.finish()
    }

    @Test func aConnectedMemberHearsOfADepartureFromTheCreator() async throws {
        let circle = try await Circle(["Creator", "Stays", "Leaves"])
        try await circle.befriend(0, 1)
        try await circle.befriend(0, 2)
        let group = try await circle.group(0, [1, 2]), leaver = circle.ids[2]
        try await circle[0].inject(GroupWire.legacyLeave + group, from: leaver)
        #expect(try await eventually { try await circle.members(1, group) == Set(circle.ids.prefix(2)) })
        await circle.finish()
    }

    @Test func textThatLooksLikeAControlLineArrives() async throws {
        let circle = try await Circle(["Writer", "Reader"])
        try await circle.befriend(0, 1)
        let writer = circle.ids[0], reader = circle.ids[1], group = try await circle.group(0, [1])
        let stadium = try await circle[0].createStadium(named: "Saha")
        _ = try await circle[1].joinStadium(circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion]))
        #expect(try await eventually { try await circle[1].stadium(stadium) != nil })
        for text in Self.typed {
            circle.devices[0].clock.advance(seconds: 1)
            circle.devices[1].clock.advance(seconds: 1)
            try await circle[0].send(text, to: reader)
            try await circle[0].send(text, toGroup: group)
            try await circle[0].post([.text(text)], toStadium: stadium)
        }
        let expected = Self.typed
        #expect(try await eventually { try await circle[1].messages(with: writer).map(\.content.content) == expected })
        #expect(try await eventually { try await circle.texts(1, group) == expected })
        #expect(try await eventually { try await circle.posts(1, stadium) == expected })
        #expect(try await circle[1].messages(with: writer).allSatisfy { $0.content.kind == .text && $0.content.replyTo == nil })
        #expect(try await circle.members(1, group) == Set(circle.ids))
        await circle.finish()
    }

    @Test func theMarkOfTypedTextIsNotShown() {
        for text in Self.typed {
            let sent = MessageBody.typed(text), reply = MessageBody(MessageBody.reply(to: "m1", sent))
            #expect(sent == "\u{200B}" + text)
            #expect(MessageBody(sent).kind == .text && MessageBody(sent).content == text)
            #expect(reply.replyTo == "m1" && reply.kind == .text && reply.content == text)
        }
        #expect(MessageBody("\u{200B}merhaba").content == "\u{200B}merhaba")
        #expect(MessageBody("\u{200B}\u{200B}STDX:a").content == "\u{200B}\u{200B}STDX:a")
        let long = String(repeating: "\u{200B}", count: 200_000) + "STDX:a"
        #expect(MessageBody(long).content.utf8.count == long.utf8.count)
    }

    @Test func aScheduledControlLineIsSentAsText() async throws {
        let circle = try await Circle(["Writer", "Reader"])
        try await circle.befriend(0, 1)
        try await circle[0].schedule("STADE_TYP_V1:1", to: circle.ids[1], at: circle.devices[0].clock.now)
        try await circle[0].sendDueMessages()
        #expect(try await eventually { try await circle[1].messages(with: circle.ids[0]).map(\.content.content) == ["STADE_TYP_V1:1"] })
        await circle.finish()
    }

    @Test func oneCreatorCannotLeaveCountlessJoinsWaiting() async throws {
        let circle = try await Circle(["Creator", "Guest"])
        try await circle.befriend(0, 1)
        await circle.disconnectAll()
        let creator = circle.ids[0]
        func invite(_ index: Int) async throws {
            let code = RoomInvitation(id: "g\(index)", name: "g\(index)", token: "synthetic", creatorID: creator).groupCode
            try await circle[1].inject(GroupWire.invite + code, from: creator)
        }
        for index in 0..<32 { try await invite(index) }
        try await invite(0)
        #expect(try await circle[1].snapshot().pendingJoins.count == 32)
        for index in 32..<35 { try await invite(index) }
        let waiting = try await circle[1].snapshot().pendingJoins.map(\.id)
        #expect(Set(waiting) == Set(([0] + Array(4..<35)).map { "g\($0)" }))
        await circle.finish()
    }

    @Test func someoneWhoWasRemovedIsNotCountedAsReached() async throws {
        let circle = try await Circle(["Creator", "Stays", "Goes"])
        try await circle.befriend(0, 1)
        try await circle.befriend(0, 2)
        let group = try await circle.group(0, [1, 2]), goes = circle.ids[2]
        await circle.disconnectAll()
        try await circle[0].send("son", toGroup: group)
        try await circle[0].removeMember(goes, fromGroup: group)
        try await circle.connect(0, 2)
        #expect(try await eventually { try await circle[0].look { try $0.outgoing(to: goes).isEmpty } })
        #expect(try await circle[0].groupMessages(group).first?.deliveredCount == 0)
        try await circle.connect(0, 1)
        #expect(try await eventually { try await circle[0].groupMessages(group).first?.deliveredCount == 1 })
        await circle.finish()
    }

    @Test func aRemovalThatCameBeforeTheListStillCounts() async throws {
        let circle = try await Circle(["Creator", "Relay", "Reader", "Goes"])
        for pair in [(0, 1), (0, 2), (0, 3), (1, 2)] { try await circle.befriend(pair.0, pair.1) }
        let group = try await circle.group(0, [1, 2, 3]), reader = circle.ids[2], goes = circle.ids[3]
        await circle.disconnectAll()
        let frame = try await circle[0].look {
            try GroupFrame.signed(by: $0.owner, groupID: group, messageID: "k", timestamp: 1, needsRelay: [reader], payload: GroupPayload.kick(goes).encoded).encoded
        }
        try await circle[2].edit { try $0.removeMember(goes, of: group) }
        try await circle[2].inject(frame, id: "k", from: circle.ids[1])
        try await circle[2].edit { try $0.addMember(goes, to: group) }
        try await circle[2].inject(frame, id: "k", from: circle.ids[0])
        #expect(try await circle.members(2, group) == Set(circle.ids.prefix(3)))
        await circle.finish()
    }
}

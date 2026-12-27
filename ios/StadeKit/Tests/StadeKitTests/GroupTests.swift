import Foundation
import StadeCrypto
import Testing
@testable import StadeKit

@Suite("Group frames and rosters")
struct GroupFrameTests {
    private let owner = try! LocalIdentity.generate(nickname: "Owner", createdAt: 0)
    private let member = try! LocalIdentity.generate(nickname: "Member", createdAt: 0)
    private let group = String(repeating: "ab", count: 16)

    private func frame(needs: [String] = [], payload: String = "merhaba:\nsatır 🧅") throws -> GroupFrame {
        try .signed(by: owner, groupID: group, messageID: "m1", timestamp: 42, needsRelay: needs, payload: payload)
    }

    private func verifies(_ frame: GroupFrame, relayed: Bool) -> Bool {
        frame.isVerified(signingKey: owner.signing.publicKey, dsaKey: owner.dsa.publicKey, requiresPostQuantum: relayed)
    }

    @Test func framesSurviveEncoding() throws {
        for needs in [[], ["a"], ["a", "b"]] {
            let original = try frame(needs: needs)
            let parsed = try #require(GroupFrame(original.encoded))
            #expect(parsed == original && verifies(parsed, relayed: !needs.isEmpty))
            #expect((parsed.postQuantumSignature != nil) == !needs.isEmpty)
        }
    }

    @Test func relayedFramesNeedThePostQuantumSignature() throws {
        #expect(!verifies(try frame(), relayed: true))
        var signed = try frame(needs: ["x"])
        signed.postQuantumSignature![0] ^= 1
        #expect(!verifies(signed, relayed: false) && !verifies(signed, relayed: true))
    }

    @Test func anyChangedFieldBreaksTheSignature() throws {
        let good = try frame(needs: ["x"])
        func changed(
            group: String? = nil, sender: String? = nil, id: String? = nil, time: Int64? = nil, needs: [String]? = nil, payload: String? = nil
        ) -> GroupFrame {
            GroupFrame(
                groupID: group ?? good.groupID, senderID: sender ?? good.senderID, messageID: id ?? good.messageID,
                timestamp: time ?? good.timestamp, needsRelay: needs ?? good.needsRelay, signature: good.signature,
                postQuantumSignature: good.postQuantumSignature, payload: payload ?? good.payload
            )
        }
        #expect(verifies(changed(), relayed: true))
        for forged in [
            changed(group: "other"), changed(sender: member.id), changed(id: "m2"), changed(time: 43), changed(needs: []),
            changed(payload: "other")
        ] { #expect(!verifies(forged, relayed: true)) }
        #expect(!good.isVerified(signingKey: member.signing.publicKey, dsaKey: member.dsa.publicKey, requiresPostQuantum: true))
    }

    @Test func malformedFramesAreRefused() throws {
        let good = try frame().encoded
        #expect(GroupFrame(good.replacingOccurrences(of: "\n", with: "")) == nil)
        #expect(GroupFrame(good.replacingOccurrences(of: ":42:", with: ":x:")) == nil)
        #expect(GroupFrame(good.replacingOccurrences(of: ":42:", with: ":42:1:")) == nil)
        #expect(GroupFrame(good.replacingOccurrences(of: ":m1:", with: "::")) == nil)
        #expect(GroupFrame(GroupWire.frame + "g:s:m:1::***:\nx") == nil)
    }

    @Test func rostersAreSignedByTheirCreator() throws {
        let entries = [member.rosterEntry, owner.rosterEntry]
        let roster = try GroupRoster.signed(by: owner, groupID: group, epoch: 3, name: "Ad:\u{1}ı", entries: entries)
        let parsed = try #require(GroupRoster(roster.encoded))
        #expect(parsed == roster && parsed.name == "Ad:ı" && parsed.isVerified(creatorID: owner.id))
        #expect(!parsed.isVerified(creatorID: member.id))
        let moved = GroupRoster(
            groupID: group, epoch: 4, name: roster.name, entries: entries, signature: roster.signature,
            postQuantumSignature: roster.postQuantumSignature
        )
        #expect(!moved.isVerified(creatorID: owner.id))
        #expect(GroupRoster(roster.encoded + "\nbroken") == nil)
        #expect(GroupRoster(roster.encoded.replacingOccurrences(of: ":3:", with: ":-3:")) == nil)
    }

    @Test func invitationCodesSurviveCaseAndSpace() throws {
        let room = RoomInvitation(id: group, name: "Şehir", token: "token", creatorID: owner.id)
        #expect(RoomInvitation.group("  " + room.groupCode.lowercased() + "\n") == room)
        #expect(RoomInvitation.group("STADE-GRP:AAAA") == nil && RoomInvitation.group("STADE2-AAAA") == nil)
        let (invitation, stadium) = try #require(RoomInvitation.stadium(room.stadiumCode(after: "STADE2-X")))
        #expect(invitation == "STADE2-X" && stadium == room)
    }
}

@Suite("Groups")
struct GroupTests {
    @Test func aGroupCarriesEveryKindOfMessage() async throws {
        let circle = try await Circle(["Ayşe", "Bora", "Cem"])
        try await circle.befriend(0, 1)
        try await circle.befriend(0, 2)
        try await circle.befriend(1, 2)
        let group = try await circle.group(0, [1, 2])
        try await circle[0].send("bir", toGroup: group)
        #expect(try await eventually { try await circle.texts(1, group) == ["bir"] })
        #expect(try await eventually { try await circle.texts(2, group) == ["bir"] })
        let first = try #require(try await circle[1].groupMessages(group).first)
        #expect(first.senderName == "Ayşe" && !first.isOutgoing)
        circle.devices[1].clock.advance(seconds: 1)
        try await circle[1].send("iki", toGroup: group, replyingTo: first.id)
        try await circle[2].react(with: "👍", toGroupMessage: first.id)
        #expect(try await eventually { try await circle[2].groupMessages(group).last?.content.replyTo == first.id })
        #expect(try await eventually { try await circle[0].groupMessages(group).first?.reactions == [Reaction(memberID: circle.ids[2], emoji: "👍")] })
        try await circle[2].react(with: "👍", toGroupMessage: first.id)
        #expect(try await eventually { try await circle[0].groupMessages(group).first?.reactions == [] })
        circle.devices[2].clock.advance(seconds: 2)
        try await circle[2].send(.voice(opus: Data([1, 2, 3]), milliseconds: 1500), toGroup: group)
        try await circle[2].send(.sticker(Data([4])), toGroup: group)
        try await circle[2].send(.video(Data([5]), caption: "açıklama"), toGroup: group)
        #expect(try await eventually { Set(try await circle[0].groupMessages(group).map(\.content.kind)) == [.text, .voice, .sticker, .video] })
        #expect(try await eventually { try await circle[0].groupMessages(group).first?.deliveredCount == 2 })
        let summary = try #require(try await circle[0].snapshot().groups.first)
        #expect(summary.unread == 4 && summary.memberCount == 3 && summary.isCreator)
        try await circle[0].markRead(group: group)
        #expect(try await circle[0].snapshot().groups.first?.unread == 0)
        await circle.finish()
    }

    @Test func messagesReachMembersWhoAreNotContactsThroughARelay() async throws {
        let circle = try await Circle(["Hub", "Left", "Right"])
        try await circle.befriend(0, 1)
        try await circle.befriend(0, 2)
        let group = try await circle.group(0, [1, 2])
        try await circle[1].send("through the hub", toGroup: group)
        #expect(try await eventually { try await circle.texts(2, group) == ["through the hub"] })
        let received = try #require(try await circle[2].groupMessages(group).first)
        #expect(received.senderID == circle.ids[1] && received.senderName == String(circle.ids[1].suffix(6)))
        #expect(try await eventually { try await circle[1].groupMessages(group).first?.deliveredCount == 2 })
        try await circle[2].leaveGroup(group)
        #expect(try await eventually { try await circle.members(1, group) == Set(circle.ids.prefix(2)) })
        #expect(try await circle[2].group(group) == nil)
        #expect(try await circle[2].groupMessages(group).isEmpty)
        await circle.finish()
    }

    @Test func aRemovedMemberIsOutUntilInvitedAgain() async throws {
        let circle = try await Circle(["Owner", "Stays", "Goes"])
        try await circle.befriend(0, 1)
        try await circle.befriend(0, 2)
        try await circle.befriend(1, 2)
        let group = try await circle.group(0, [1, 2])
        let oldCode = try await circle[0].groupInvitation(group)
        try await circle[0].removeMember(circle.ids[2], fromGroup: group)
        #expect(try await eventually { try await circle[2].group(group) == nil })
        #expect(try await eventually { try await circle.members(1, group) == Set(circle.ids.prefix(2)) })
        #expect(try await eventually { try await circle[0].group(group)?.epoch == circle[1].group(group)?.epoch })

        _ = try await circle[2].joinGroup(oldCode)
        try await circle[0].send("after", toGroup: group)
        #expect(try await eventually { try await circle.texts(1, group) == ["after"] })
        #expect(try await circle.members(0, group).count == 2)
        #expect(try await circle[2].group(group) == nil)

        try await circle[0].invite([circle.ids[2]], toGroup: group)
        for index in 0..<3 { #expect(try await eventually { try await circle.members(index, group) == Set(circle.ids) }) }
        try await circle[2].send("back", toGroup: group)
        #expect(try await eventually { try await circle.texts(1, group).contains("back") })
        #expect(try await eventually { try await circle.texts(0, group).contains("back") })
        await circle.finish()
    }

    @Test func framesFromTheWrongPeopleAreIgnored() async throws {
        let circle = try await Circle(["Owner", "Member", "Outsider"])
        for pair in [(0, 1), (0, 2), (1, 2)] { try await circle.befriend(pair.0, pair.1) }
        let group = try await circle.group(0, [1])
        await circle.disconnectAll()
        let outsider = try await circle[2].look { try GroupFrame.signed(by: $0.owner, groupID: group, messageID: "o", timestamp: 1, needsRelay: [], payload: "x") }
        let genuine = try await circle[1].look { try GroupFrame.signed(by: $0.owner, groupID: group, messageID: "g", timestamp: 1, needsRelay: [], payload: "x") }
        let relayable = try await circle[1].look { try GroupFrame.signed(by: $0.owner, groupID: group, messageID: "r", timestamp: 1, needsRelay: ["z"], payload: "x") }
        try await circle[0].inject(outsider.encoded, id: "o", from: circle.ids[2])
        try await circle[0].inject(relayable.encoded, id: "r", from: circle.ids[2])
        try await circle[0].inject(genuine.encoded, id: "other", from: circle.ids[1])
        try await circle[0].inject(genuine.encoded, id: "g", at: 2, from: circle.ids[1])
        try await circle[0].inject(GroupWire.legacyMessage + group + ":" + circle.ids[1] + "\nforged", from: circle.ids[2])
        #expect(try await circle.texts(0, group).isEmpty)
        try await circle[0].inject(genuine.encoded, id: "g", from: circle.ids[1])
        try await circle[0].inject(genuine.encoded, id: "g", from: circle.ids[1])
        #expect(try await circle.texts(0, group) == ["x"])
        await circle.finish()
    }

    @Test func onlyTheCreatorRemovesMembers() async throws {
        let circle = try await Circle(["Owner", "Member", "Other"])
        for pair in [(0, 1), (0, 2), (1, 2)] { try await circle.befriend(pair.0, pair.1) }
        let group = try await circle.group(0, [1, 2])
        await circle.disconnectAll()
        await #expect(throws: RoomFailure.notCreator) { try await circle[1].removeMember(circle.ids[2], fromGroup: group) }
        await #expect(throws: RoomFailure.notCreator) { try await circle[1].groupInvitation(group) }
        let everyone = Set(circle.ids), target = circle.ids[2]
        let forged = try await circle[1].look {
            try GroupFrame.signed(by: $0.owner, groupID: group, messageID: "k", timestamp: 1, needsRelay: [], payload: GroupPayload.kick(target).encoded)
        }
        try await circle[0].inject(forged.encoded, id: "k", from: circle.ids[1])
        try await circle[0].inject(GroupWire.legacyKick + group + ":" + target, from: circle.ids[1])
        try await circle[2].inject(GroupWire.legacyKick + group + ":" + target, from: circle.ids[1])
        #expect(try await circle.members(0, group) == everyone)
        #expect(try await circle.members(2, group) == everyone)
        await circle.finish()
    }

    @Test func aRepeatedRemovalDoesNotPassTheCreatorsEpoch() async throws {
        let circle = try await Circle(["Owner", "Member", "Other"])
        for pair in [(0, 1), (0, 2), (1, 2)] { try await circle.befriend(pair.0, pair.1) }
        let group = try await circle.group(0, [1, 2])
        await circle.disconnectAll()
        let target = circle.ids[2]
        let frame = try await circle[0].look {
            try GroupFrame.signed(by: $0.owner, groupID: group, messageID: "k", timestamp: 1, needsRelay: ["x"], payload: GroupPayload.kick(target).encoded)
        }
        let before = try #require(try await circle[1].group(group)).epoch
        try await circle[1].inject(frame.encoded, id: "k", from: circle.ids[0])
        try await circle[1].inject(frame.encoded, id: "k", from: circle.ids[0])
        #expect(try await circle[1].group(group)?.epoch == before + 1)
        await circle.finish()
    }

    @Test func theCreatorOvertakesAMemberThatCountedARemovalTwice() async throws {
        let circle = try await Circle(["Owner", "Member", "Other"])
        for pair in [(0, 1), (0, 2), (1, 2)] { try await circle.befriend(pair.0, pair.1) }
        let group = try await circle.group(0, [1, 2])
        try await circle[0].removeMember(circle.ids[2], fromGroup: group)
        #expect(try await eventually { try await circle[0].group(group)?.epoch == circle[1].group(group)?.epoch })
        try await circle[1].edit { storage in
            var ahead = try #require(try storage.group(group))
            ahead.epoch += 1
            try storage.save(ahead)
        }
        try await circle[0].invite([circle.ids[2]], toGroup: group)
        for index in 0..<3 { #expect(try await eventually { try await circle.members(index, group) == Set(circle.ids) }) }
        await circle.finish()
    }

    @Test func staleAndForeignRostersAreIgnored() async throws {
        let circle = try await Circle(["Owner", "Member", "Other"])
        for pair in [(0, 1), (0, 2), (1, 2)] { try await circle.befriend(pair.0, pair.1) }
        let group = try await circle.group(0, [1, 2])
        await circle.disconnectAll()
        let everyone = Set(circle.ids)
        let epoch = try #require(try await circle[1].group(group)).epoch
        let stale = try await circle[0].look { try GroupRoster.signed(by: $0.owner, groupID: group, epoch: epoch - 1, name: "x", entries: [$0.owner.rosterEntry]) }
        try await circle[1].inject(stale.encoded, from: circle.ids[0])
        let current = try await circle[0].look { try GroupRoster.signed(by: $0.owner, groupID: group, epoch: epoch, name: "x", entries: [$0.owner.rosterEntry]) }
        try await circle[1].inject(current.encoded, from: circle.ids[2])
        let forged = try await circle[2].look { try GroupRoster.signed(by: $0.owner, groupID: group, epoch: epoch + 9, name: "x", entries: [$0.owner.rosterEntry]) }
        try await circle[1].inject(forged.encoded, from: circle.ids[2])
        #expect(try await circle.members(1, group) == everyone)
        let unasked = try await circle[2].look { try GroupRoster.signed(by: $0.owner, groupID: "unasked", epoch: 0, name: "x", entries: [$0.owner.rosterEntry]) }
        try await circle[1].inject(unasked.encoded, from: circle.ids[2])
        #expect(try await circle[1].group("unasked") == nil)
        try await circle[1].inject(current.encoded, from: circle.ids[0])
        #expect(try await circle.members(1, group) == everyone)
        let newer = try await circle[0].look { try GroupRoster.signed(by: $0.owner, groupID: group, epoch: epoch + 1, name: "x", entries: [$0.owner.rosterEntry]) }
        try await circle[1].inject(newer.encoded, from: circle.ids[0])
        #expect(try await circle.members(1, group) == Set(circle.ids.prefix(2)))
        await circle.finish()
    }

    @Test func anUnknownSenderIsHeldBackUntilTheRosterArrives() async throws {
        let circle = try await Circle(["Owner", "Member"])
        try await circle.befriend(0, 1)
        let group = try await circle.group(0, [1])
        await circle.disconnectAll()
        let stranger = try LocalIdentity.generate(nickname: "Stranger", createdAt: 0)
        let strangerID = stranger.id
        try await circle[1].edit { try $0.addMember(strangerID, to: group) }
        let frame = try GroupFrame.signed(by: stranger, groupID: group, messageID: "s", timestamp: 1, needsRelay: [circle.ids[1]], payload: "early")
        await #expect(throws: DeferredEnvelope.self) { try await circle[1].inject(frame.encoded, id: "s", from: circle.ids[0]) }
        #expect(try await circle.texts(1, group).isEmpty)
        let entry = stranger.rosterEntry
        try await circle[1].edit { _ = try $0.setIdentity(entry, in: group) }
        try await circle[1].inject(frame.encoded, id: "s", from: circle.ids[0])
        #expect(try await circle.texts(1, group) == ["early"])
        await circle.finish()
    }

    @Test func aMemberIdentityNeverChanges() async throws {
        let circle = try await Circle(["Owner"])
        let group = try await circle[0].createGroup(named: "x")
        let one = try LocalIdentity.generate(nickname: "One", createdAt: 0), two = try LocalIdentity.generate(nickname: "Two", createdAt: 0)
        let good = one.rosterEntry
        let mixed = GroupRoster.Entry(memberID: one.id, nickname: "x", signing: two.signing.publicKey, dsa: two.dsa.publicKey)
        let silent = GroupRoster.Entry(memberID: one.id, nickname: " ", signing: good.signing, dsa: good.dsa)
        let results = try await circle[0].look { storage in
            try [storage.setIdentity(mixed, in: group), storage.setIdentity(good, in: group), storage.setIdentity(mixed, in: group), storage.setIdentity(silent, in: group)]
        }
        #expect(results == [false, true, false, true])
        #expect(try await circle[0].group(group)?.members.last?.name == "One")
        await circle.finish()
    }

    @Test func waitingMessagesSurviveANewSession() async throws {
        let circle = try await Circle(["Owner", "Member"])
        try await circle.befriend(0, 1)
        let group = try await circle.group(0, [1])
        await circle.disconnectAll()
        try await circle[0].send("sealed for the old session", toGroup: group)
        let other = circle.ids[0]
        try await circle[1].edit { storage in
            var contact = try #require(try storage.contact(other))
            contact.hasSession = false
            try storage.save(contact)
        }
        try await circle.connect(0, 1)
        #expect(try await eventually { try await circle.texts(1, group) == ["sealed for the old session"] })
        #expect(try await eventually { try await circle[0].groupMessages(group).first?.deliveredCount == 1 })
        await circle.finish()
    }

    @Test func attachmentsOfTheLargestSizeArriveDirectlyAndThroughARelay() async throws {
        let circle = try await Circle(["Hub", "Left", "Right"])
        try await circle.befriend(0, 1)
        try await circle.befriend(0, 2)
        let group = try await circle.group(0, [1, 2])
        let contents = Data((0..<OutgoingContent.maximumBytes).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try await circle[1].send(.sticker(contents), toGroup: group)
        for index in [0, 2] {
            #expect(try await eventually { try await circle[index].groupMessages(group).first?.content.kind == .sticker })
            #expect(try await circle[index].groupMessages(group).first?.content.content.hasSuffix(contents.base64EncodedString()) == true)
        }
        #expect(throws: MediaFailure.tooLarge) { try OutgoingContent.sticker(contents + [0]) }
        await circle.disconnectAll()
        try await circle[0].edit { storage in
            for var contact in try storage.contacts() {
                contact.hasSession = false
                try storage.save(contact)
            }
        }
        try await circle[0].send(.video(contents, caption: String(repeating: "ş", count: 1000)), toGroup: group)
        try await circle.connect(1, 0)
        try await circle.connect(2, 0)
        for index in [1, 2] { #expect(try await eventually { try await circle[index].groupMessages(group).contains { $0.content.kind == .video } }) }
        try await circle[2].send("bağlantı sürüyor", toGroup: group)
        #expect(try await eventually { try await circle.texts(1, group).contains("bağlantı sürüyor") })
        await circle.finish()
    }

    @Test func aRepeatedDeliveryIsStoredAndCountedOnce() async throws {
        let circle = try await Circle(["Owner", "Member"])
        try await circle.befriend(0, 1)
        let group = try await circle.group(0, [1])
        await circle.disconnectAll()
        try await circle[0].send("tek", toGroup: group)
        let owner = circle.ids[0], member = circle.ids[1]
        let parcel = try #require(try await circle[0].look { try $0.parcels(to: member).first { $0.body.hasSuffix("\ntek") } })
        for id in [parcel.messageID, parcel.messageID, "another envelope"] { try await circle[1].inject(parcel.body, id: id, at: parcel.timestamp, from: owner) }
        #expect(try await circle.texts(1, group) == ["tek"])
        #expect(try await circle[1].snapshot().groups.first?.unread == 1)
        await circle.finish()
    }

    @Test func aCodeWorksOnceTheCreatorIsAContact() async throws {
        let circle = try await Circle(["Owner", "Guest"])
        let group = try await circle[0].createGroup(named: "Kod")
        let code = try await circle[0].groupInvitation(group)
        #expect(try await circle[1].joinGroup(code) == .needsContact(creatorID: circle.ids[0], id: group, name: "Kod"))
        #expect(try await circle[1].snapshot().pendingJoins.map(\.id) == [group])
        await #expect(throws: RoomFailure.ownInvitation) { try await circle[0].joinGroup(code) }
        await #expect(throws: RoomFailure.notAnInvitation) { try await circle[1].joinGroup("STADE-GRP:???") }
        try await circle.befriend(0, 1)
        #expect(try await eventually { try await circle.members(1, group) == Set(circle.ids) })
        #expect(try await circle[1].snapshot().pendingJoins.isEmpty)
        await #expect(throws: RoomFailure.alreadyJoined(group)) { try await circle[1].joinGroup(code) }
        await circle.finish()
    }

    @Test func aDeletedContactWhoSharesAGroupIsOnlyHidden() async throws {
        let circle = try await Circle(["Owner", "Member"])
        try await circle.befriend(0, 1)
        let group = try await circle.group(0, [1])
        try await circle[0].send("private", to: circle.ids[1])
        #expect(try await eventually { try await circle[0].messages(with: circle.ids[1]).last?.state == .delivered })
        try await circle[0].removeContact(circle.ids[1])
        #expect(try await circle[0].snapshot().chats.isEmpty)
        #expect(try await circle[0].messages(with: circle.ids[1]).isEmpty)
        await #expect(throws: MessageFailure.unknownContact) { try await circle[0].send("x", to: circle.ids[1]) }
        try await circle[1].send("not shown", to: circle.ids[0])
        try await circle[1].send("shown", toGroup: group)
        #expect(try await eventually { try await circle.texts(0, group) == ["shown"] })
        #expect(try await circle[0].messages(with: circle.ids[1]).isEmpty)
        _ = try await circle[0].accept(circle[1].invitation(), alias: "")
        #expect(try await circle[0].snapshot().chats.count == 1)
        await circle.finish()
    }
}

import Foundation
import StadeCrypto
import Testing
@testable import StadeKit

@Suite("Admission, promotion and retention")
struct AdmissionTests {
    private func refused(_ circle: Circle, _ one: Int, _ two: Int) async throws -> Bool {
        let (dialer, listener) = try await circle.dial(one, two)
        let result = await listener.result
        await circle[one].disconnect()
        _ = await dialer.result
        guard case .failure(let error) = result else { return false }
        return error as? ProtocolFailure == .notAdmitted
    }

    private func subscriber(_ circle: Circle) async throws -> String {
        let stadium = try await circle[0].createStadium(named: "Saha")
        _ = try await circle[1].joinStadium(circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion]))
        try await circle.connect(1, 0)
        #expect(try await eventually { try await circle[1].stadium(stadium) != nil })
        return stadium
    }

    private func queue(_ body: String, _ circle: Circle, from one: Int, to two: Int, id: String? = nil, at time: Int64? = nil) async throws {
        let target = circle.ids[two]
        try await circle[one].queueRaw(body, to: target, id: id, at: time)
    }

    @Test func subscribersReconnectAfterTheWindowCloses() async throws {
        let circle = try await Circle(["Host", "Guest"])
        let stadium = try await subscriber(circle)
        await circle.disconnectAll()
        circle.devices[0].clock.advance(seconds: 30 * 24 * 60 * 60)
        try await circle.connect(1, 0)
        try await circle[0].post("hâlâ", toStadium: stadium)
        #expect(try await eventually { try await circle.posts(1, stadium) == ["hâlâ"] })
        await circle.finish()
    }

    @Test func aClaimUnderAPersonalInvitationMakesAContact() async throws {
        let circle = try await Circle(["Host", "Guest"])
        let stadium = try await circle[0].createStadium(named: "Saha")
        _ = try await circle[1].joinStadium(circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion]))
        try await circle[0].edit { try $0.setNote(NoteKey.stadiumAdmission, nil) }
        try await circle[0].openInvitationWindow()
        try await circle.connect(1, 0)
        #expect(try await eventually { try await circle[1].stadium(stadium) != nil })
        #expect(try await circle[0].snapshot().chats.map(\.id) == [circle.ids[1]])
        #expect(try await circle[1].snapshot().chats.isEmpty)
        await circle.finish()
    }

    @Test func aFriendSubscribesWithEveryWindowClosed() async throws {
        let circle = try await Circle(["Host", "Friend"])
        try await circle.befriend(0, 1)
        let stadium = try await circle[0].createStadium(named: "Saha")
        let code = try await circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion])
        try await circle[0].edit { try $0.setNote(NoteKey.stadiumAdmission, nil) }
        _ = try await circle[1].joinStadium(code)
        #expect(try await eventually { try await circle[1].stadium(stadium) != nil })
        #expect(try await circle[0].snapshot().chats.count == 1)
        #expect(try await circle[1].snapshot().chats.count == 1)
        await circle.finish()
    }

    @Test func aWindowThatCannotBeReadRefusesEveryone() async throws {
        let circle = try await Circle(["Host", "Guest"])
        let stadium = try await circle[0].createStadium(named: "Saha")
        _ = try await circle[1].joinStadium(circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion]))
        try await circle[0].edit { try $0.setNote(NoteKey.stadiumAdmission, "damaged") }
        let (dialer, listener) = try await circle.dial(1, 0)
        await #expect(throws: (any Error).self) { try await listener.value }
        _ = await dialer.result
        #expect(try await circle[0].look { try $0.contacts().isEmpty })
        await circle.finish()
    }

    @Test func movingTheClockBackClosesTheWindow() async throws {
        let circle = try await Circle(["Host"])
        let stadium = try await circle[0].createStadium(named: "Saha")
        _ = try await circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion])
        #expect(try await circle[0].admitsSubscribers())
        circle.devices[0].clock.advance(seconds: -60)
        #expect(try await !circle[0].admitsSubscribers())
        circle.devices[0].clock.advance(seconds: 120)
        #expect(try await !circle[0].admitsSubscribers())
        await circle.finish()
    }

    @Test func aWrongTokenReleasesTheHiddenSubscriber() async throws {
        let circle = try await Circle(["Host", "Guest"])
        let stadium = try await circle[0].createStadium(named: "Saha")
        let invitation = try await circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion])
        let handshake = try #require(RoomInvitation.stadium(invitation)).invitation
        let forged = RoomInvitation(id: stadium, name: "Saha", token: "0", creatorID: circle.ids[0]).stadiumCode(after: handshake)
        _ = try await circle[1].joinStadium(forged)
        let (dialer, listener) = try await circle.dial(1, 0)
        #expect(try await eventually { try await circle[0].look { try !$0.contacts().isEmpty } })
        #expect(try await eventually { try await circle[0].look { try $0.contacts().isEmpty } })
        #expect(try await circle[0].stadium(stadium)?.subscriberCount == 0)
        #expect(try await circle[1].stadium(stadium) == nil)
        await circle.disconnectAll()
        _ = await (dialer.result, listener.result)
        await circle.finish()
    }

    @Test func onlyAMemberCanAskToBecomeAContact() async throws {
        let circle = try await Circle(["Host", "Guest"])
        let stadium = try await subscriber(circle)
        let guest = circle.ids[1]
        await circle.disconnectAll()
        try await circle[0].edit { try $0.removeSubscriber(guest, of: stadium) }
        try await circle[0].inject(GroupWire.promotion, from: guest)
        #expect(try await circle[0].snapshot().chats.isEmpty)
        try await circle[0].inject("not stored", from: guest)
        #expect(try await circle[0].look { try $0.messages(with: guest).isEmpty })
        try await circle[0].edit { try $0.addSubscriber(guest, to: stadium) }
        try await circle[0].inject(GroupWire.promotion, from: guest)
        #expect(try await circle[0].snapshot().chats.map(\.id) == [guest])
        await circle.finish()
    }

    @Test func subscribersCannotReachTheContactSurface() async throws {
        let circle = try await Circle(["Host", "Guest"])
        _ = try await subscriber(circle)
        let guest = circle.ids[1]
        await circle.disconnectAll()
        let code = RoomInvitation(id: "g", name: "n", token: "t", creatorID: guest).groupCode
        for body in [
            ProfileBody.avatar(Data([1])), ProfileBody.profile(bio: "x", status: "y"), GroupWire.invite + code,
            ControlBody.vanishStart(id: "v", startedAt: circle.devices[0].clock.now, duration: 1_800_000).encoded
        ] { try await circle[0].inject(body, from: guest) }
        let contact = try await circle[0].look { try $0.contact(guest) }
        #expect(contact?.profile == ContactProfile())
        #expect(try await circle[0].snapshot().pendingJoins.isEmpty)
        #expect(try await circle[0].look { try $0.vanishSessions(with: guest).isEmpty })
        await circle.finish()
    }

    @Test func aDeletedContactStaysOutUntilAddedAgain() async throws {
        let circle = try await Circle(["One", "Two", "Three"])
        try await circle.befriend(0, 1)
        try await circle[0].removeContact(circle.ids[1])
        await circle.disconnectAll()
        try await circle[0].openInvitationWindow()
        #expect(try await refused(circle, 1, 0))
        #expect(try await circle[0].snapshot().chats.isEmpty)
        _ = try await circle[1].accept(circle[0].invitation(), alias: "")
        try await circle.connect(1, 0)
        #expect(try await circle[0].snapshot().chats.count == 1)

        try await circle[0].closeInvitationWindow()
        _ = try await circle[2].accept(circle[0].invitation(), alias: "")
        #expect(try await refused(circle, 2, 0))
        await circle.finish()
    }

    @Test func aHeldBackEnvelopeIsDeliveredLater() async throws {
        let circle = try await Circle(["Owner", "Member"])
        try await circle.befriend(0, 1)
        let group = try await circle.group(0, [1])
        let stranger = try LocalIdentity.generate(nickname: "Stranger", createdAt: 0)
        let strangerID = stranger.id, entry = stranger.rosterEntry
        try await circle[1].edit { try $0.addMember(strangerID, to: group) }
        let frame = try GroupFrame.signed(by: stranger, groupID: group, messageID: "early", timestamp: 5, needsRelay: [circle.ids[1]], payload: "early")
        try await queue(frame.encoded, circle, from: 0, to: 1, id: "early", at: 5)
        try await circle[0].send("sonraki", to: circle.ids[1])
        #expect(try await eventually { try await circle[1].messages(with: circle.ids[0]).map(\.body) == ["sonraki"] })
        #expect(try await circle.texts(1, group).isEmpty)
        let member = circle.ids[1]
        #expect(try await circle[0].look { try $0.hasParcel("early", to: member) })
        try await circle[1].edit { try $0.setIdentity(entry, in: group) }
        await circle.disconnectAll()
        try await circle.connect(0, 1)
        #expect(try await eventually { try await circle.texts(1, group) == ["early"] })
        #expect(try await eventually { try await circle[0].look { try !$0.hasParcel("early", to: member) } })
        await circle.finish()
    }

    @Test func automaticWorkEndsWithItsRoom() async throws {
        let circle = try await Circle(["Owner"])
        let peer = try LocalIdentity.generate(nickname: "Peer", createdAt: 0), other = try LocalIdentity.generate(nickname: "Other", createdAt: 0)
        for person in [peer, other] { _ = try await circle[0].accept(Invitation.create(owner: person), alias: "") }
        let group = try await circle[0].createGroup(named: "x"), peerID = peer.id, otherID = other.id
        func prepare() async throws {
            try await circle[0].edit { storage in
                for id in [peerID, otherID] {
                    try storage.addMember(id, to: group)
                    try storage.save(ParcelRecord(contactID: id, messageID: "relay", timestamp: 1, body: "x", roomID: group, isAutomatic: true))
                    try storage.save(ParcelRecord(contactID: id, messageID: "own", timestamp: 1, body: "x", roomID: group))
                }
            }
        }
        func waiting(_ id: String) async throws -> [String] { try await circle[0].look { try $0.parcels(to: id).map(\.messageID).sorted() } }
        try await prepare()
        try await circle[0].edit { try $0.removeMember(peerID, of: group) }
        #expect(try await waiting(peerID) == ["own"])
        #expect(try await waiting(otherID) == ["own", "relay"])
        try await prepare()
        try await circle[0].edit { storage in
            try storage.save(GroupMessageRecord(id: "relay", groupID: group, senderID: peerID, body: "x", timestamp: 1, isOutgoing: false))
            try storage.removeGroupMessage("relay", in: group)
        }
        #expect(try await waiting(otherID) == ["own"])
        try await prepare()
        try await circle[0].edit { try $0.removeGroup(group) }
        #expect(try await waiting(peerID) == ["own"])
        await circle.finish()
    }

    @Test func recordsWrittenBeforeRoomsStillOpen() async throws {
        let circle = try await Circle(["One", "Two"])
        try await circle.befriend(0, 1)
        try await circle[0].send("eski", to: circle.ids[1])
        await circle.disconnectAll()
        let peer = circle.ids[1]
        try await circle[0].edit { storage in
            let stored = try #require(try storage.records.get(.contact, id: peer))
            var fields = try #require(try JSONSerialization.jsonObject(with: stored) as? [String: Any])
            for name in ["kind", "groupProtocol", "isMuted", "profile", "isReAdding"] { #expect(fields.removeValue(forKey: name) != nil) }
            try storage.records.put(.contact, id: peer, JSONSerialization.data(withJSONObject: fields))
        }
        let chat = try #require(try await circle[0].snapshot().chats.first)
        #expect(chat.id == peer && !chat.isMuted && chat.profile == ContactProfile())
        #expect(try await circle[0].look { try $0.contact(peer)?.groupProtocol } == 1)
        try await circle.connect(0, 1)
        #expect(try await circle[0].look { try $0.contact(peer)?.groupProtocol } == GroupWire.protocolVersion)
        await circle.finish()
    }

    @Test func searchCoversEveryRoomWithoutMedia() async throws {
        let circle = try await Circle(["One", "Two"])
        try await circle.befriend(0, 1)
        let group = try await circle.group(0, [1], named: "Grup")
        let stadium = try await circle[0].createStadium(named: "Saha")
        try await circle[0].send("Elma direct", to: circle.ids[1])
        try await circle[0].send("elma group", toGroup: group)
        try await circle[0].post("ELMA stadium", toStadium: stadium)
        try await circle[0].post(.video(Data("elma".utf8), caption: "elma"), toStadium: stadium)
        #expect(Set(try await circle[0].search("elma").map(\.kind)) == [.contact, .group, .stadium])
        #expect(try await circle[0].search("elma", in: .stadium, id: stadium).count == 1)
        #expect(try await circle[0].messages(of: .videos, in: .stadium, id: stadium).count == 1)
        #expect(try await circle[0].search("  ").isEmpty)
        await circle.finish()
    }
}

@Suite("Older members")
struct LegacyGroupTests {
    @Test func membersWithoutFramesGetTheOldBodies() async throws {
        let circle = try await Circle(["Owner"])
        let old = try LocalIdentity.generate(nickname: "Old", createdAt: 0), oldID = old.id
        _ = try await circle[0].accept(Invitation.create(owner: old), alias: "")
        let group = try await circle[0].createGroup(named: "Eski", inviting: [oldID])
        let token = try #require(try await circle[0].look { try $0.group(group)?.token })
        try await circle[0].inject(JoinRequest(id: group, token: token).encoded(GroupWire.join), from: oldID)
        try await circle[0].send("selam", toGroup: group)
        try await circle[0].inject(GroupWire.legacyMessage + group + ":" + oldID + "\ncevap", from: oldID)
        let reply = try #require(try await circle[0].groupMessages(group).first { !$0.isOutgoing })
        #expect(reply.content.content == "cevap")
        let reaction = ControlBody.reaction(target: reply.id, adds: true, emoji: "👍").encoded
        try await circle[0].inject(GroupWire.legacyReaction + group + ":" + reaction, from: oldID)
        #expect(try await circle[0].groupMessages(group).first { $0.id == reply.id }?.reactions.count == 1)
        let bodies = try await circle[0].look { try $0.parcels(to: oldID).map(\.body) }
        #expect(bodies.contains { $0.hasPrefix(GroupWire.welcome + group + ":Eski\n") } && bodies.contains(GroupWire.legacyMessage + group + ":" + circle.ids[0] + "\nselam"))
        #expect(!bodies.contains { $0.hasPrefix(GroupWire.frame) || $0.hasPrefix(GroupWire.roster) })
        try await circle[0].inject(GroupWire.legacyLeave + group, from: oldID)
        #expect(try await circle.members(0, group) == [circle.ids[0]])
        await circle.finish()
    }

    @Test func aReactionCannotReachAnotherGroup() async throws {
        let circle = try await Circle(["Owner"])
        let old = try LocalIdentity.generate(nickname: "Old", createdAt: 0), oldID = old.id
        _ = try await circle[0].accept(Invitation.create(owner: old), alias: "")
        let mine = try await circle[0].createGroup(named: "Mine"), shared = try await circle[0].createGroup(named: "Shared")
        try await circle[0].edit { try $0.addMember(oldID, to: shared) }
        try await circle[0].send("private", toGroup: mine)
        let target = try #require(try await circle[0].groupMessages(mine).first).id
        let reaction = ControlBody.reaction(target: target, adds: true, emoji: "👍").encoded
        try await circle[0].inject(GroupWire.legacyReaction + shared + ":" + reaction, from: oldID)
        #expect(try await circle[0].groupMessages(mine).first?.reactions == [])
        await circle.finish()
    }

    @Test func anOldWelcomeNeedsAPendingRequest() async throws {
        let circle = try await Circle(["Guest"])
        let creator = try LocalIdentity.generate(nickname: "Creator", createdAt: 0), creatorID = creator.id
        _ = try await circle[0].accept(Invitation.create(owner: creator), alias: "")
        let welcome = GroupWelcome(groupID: "g", name: "Eski", memberIDs: [creatorID, circle.ids[0]]).encoded
        try await circle[0].inject(welcome, from: creatorID)
        #expect(try await circle[0].group("g") == nil)
        _ = try await circle[0].joinGroup(RoomInvitation(id: "g", name: "Eski", token: "t", creatorID: creatorID).groupCode)
        try await circle[0].inject(welcome, from: creatorID)
        #expect(try await circle.members(0, "g") == [creatorID, circle.ids[0]])
        await circle.finish()
    }
}

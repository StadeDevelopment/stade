import Foundation
import StadeCrypto
import Testing
@testable import StadeKit

@Suite("Stadiums")
struct StadiumTests {
    private func subscribed(_ circle: Circle, _ owner: Int, _ subscriber: Int, _ stadium: String) async throws {
        let code = try await circle[owner].stadiumInvitation(stadium, addresses: [syntheticOnion])
        _ = try await circle[subscriber].joinStadium(code)
        if await !circle[subscriber].isConnected(to: circle.ids[owner]) { try await circle.connect(subscriber, owner) }
        #expect(try await eventually { try await circle[subscriber].stadium(stadium) != nil })
    }

    @Test func aStrangerSubscribesWithoutBecomingAContact() async throws {
        let circle = try await Circle(["Owner", "Subscriber"])
        let stadium = try await circle[0].createStadium(named: "Saha")
        try await circle[0].setAbout("ilk\nikinci", ofStadium: stadium)
        try await subscribed(circle, 0, 1, stadium)
        #expect(try await circle[0].snapshot().chats.isEmpty)
        #expect(try await circle[1].snapshot().chats.isEmpty)
        try await circle[0].post("duyuru", toStadium: stadium)
        #expect(try await eventually { try await circle.posts(1, stadium) == ["duyuru"] })
        let seen = try #require(try await circle[1].stadium(stadium))
        #expect(seen.name == "Saha" && !seen.isOwner && seen.subscriberCount == 1 && !seen.isOfficial)
        await #expect(throws: RoomFailure.notCreator) { try await circle[1].post("x", toStadium: stadium) }
        await #expect(throws: MessageFailure.unknownContact) { try await circle[1].send("x", to: circle.ids[0]) }
        await circle.disconnectAll()
        try await circle.connect(1, 0)
        #expect(try await eventually { try await circle[1].stadium(stadium)?.about == "ilk\nikinci" })
        let post = try #require(try await circle[0].stadiumMessages(stadium).first)
        try await circle[0].deleteStadiumMessage(post.id, inStadium: stadium)
        #expect(try await eventually { try await circle.posts(1, stadium).isEmpty })
        await circle.finish()
    }

    @Test func leavingReleasesTheOwner() async throws {
        let circle = try await Circle(["Owner", "Subscriber"])
        let stadium = try await circle[0].createStadium(named: "Saha")
        try await subscribed(circle, 0, 1, stadium)
        await #expect(throws: RoomFailure.ownerCannotLeave) { try await circle[0].leaveStadium(stadium) }
        try await circle[1].leaveStadium(stadium)
        #expect(try await circle[1].stadium(stadium) == nil)
        #expect(try await eventually { try await circle[0].stadium(stadium)?.subscriberCount == 0 })
        #expect(try await eventually { try await circle[1].look { try $0.contacts().isEmpty } })
        #expect(try await eventually { try await circle[0].look { try $0.contacts().isEmpty } })
        #expect(try await circle[1].intent(toward: circle.ids[0]).isForgotten)
        await circle.finish()
    }

    @Test func deletingTellsEverySubscriber() async throws {
        let circle = try await Circle(["Owner", "One", "Friend"])
        try await circle.befriend(0, 2)
        let stadium = try await circle[0].createStadium(named: "Saha")
        try await subscribed(circle, 0, 1, stadium)
        try await circle[0].invite([circle.ids[2]], toStadium: stadium, addresses: [syntheticOnion])
        #expect(try await eventually { try await circle[2].stadium(stadium) != nil })
        #expect(try await eventually { try await circle[0].stadium(stadium)?.subscriberCount == 2 })
        try await circle[0].deleteStadium(stadium)
        #expect(try await eventually { try await circle[1].stadium(stadium) == nil })
        #expect(try await eventually { try await circle[2].stadium(stadium) == nil })
        #expect(try await eventually { try await circle[0].look { try $0.contacts().count == 1 } })
        #expect(try await circle[2].snapshot().chats.count == 1)
        await circle.finish()
    }

    @Test func onlyTheCreatorSpeaksForAStadium() async throws {
        let circle = try await Circle(["Owner", "Subscriber", "Other"])
        for pair in [(0, 1), (0, 2), (1, 2)] { try await circle.befriend(pair.0, pair.1) }
        let stadium = try await circle[0].createStadium(named: "Saha")
        try await subscribed(circle, 0, 1, stadium)
        try await circle[0].post("gerçek", toStadium: stadium)
        #expect(try await eventually { try await circle.posts(1, stadium) == ["gerçek"] })
        let post = try #require(try await circle[1].stadiumMessages(stadium).first).id
        await circle.disconnectAll()
        for body in [
            StadiumBody.message(id: stadium, count: 9, body: "sahte"), .count(id: stadium, count: 9), .about(id: stadium, text: "sahte"),
            .deletion(id: stadium), .messageDeletion(id: stadium, messageID: post), .welcome(id: stadium, count: 9, name: "sahte")
        ] {
            try await circle[1].inject(body.encoded, from: circle.ids[2])
            try await circle[0].inject(body.encoded, from: circle.ids[1])
        }
        #expect(try await circle.posts(1, stadium) == ["gerçek"])
        #expect(try await circle.posts(0, stadium) == ["gerçek"])
        let kept = try #require(try await circle[1].stadium(stadium))
        #expect(kept.about.isEmpty && kept.subscriberCount == 1 && kept.name == "Saha")
        try await circle[1].inject(StadiumBody.welcome(id: "unasked", count: 1, name: "x").encoded, from: circle.ids[2])
        #expect(try await circle[1].stadium("unasked") == nil)
        try await circle[0].inject(StadiumBody.join(JoinRequest(id: stadium, token: "wrong")).encoded, from: circle.ids[2])
        #expect(try await circle[0].stadium(stadium)?.subscriberCount == 1)
        await circle.finish()
    }

    @Test func strangersNeedAnOpenWindow() async throws {
        let circle = try await Circle(["Owner", "Subscriber", "Stranger"])
        let stadium = try await circle[0].createStadium(named: "Saha")
        let code = try await circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion])
        _ = try await circle[2].accept(circle[0].invitation(), alias: "")
        let (dialer, listener) = try await circle.dial(2, 0)
        await #expect(throws: ProtocolFailure.notAdmitted) { try await listener.value }
        _ = await dialer.result
        circle.devices[0].clock.advance(seconds: 8 * 24 * 60 * 60)
        _ = try await circle[1].joinStadium(code)
        let (late, closed) = try await circle.dial(1, 0)
        await #expect(throws: ProtocolFailure.notAdmitted) { try await closed.value }
        _ = await late.result
        _ = try await circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion])
        try await circle.connect(1, 0)
        #expect(try await eventually { try await circle[1].stadium(stadium) != nil })
        await circle.finish()
    }

    @Test func aFriendWhoSubscribesStaysAFriend() async throws {
        let circle = try await Circle(["Owner", "Friend"])
        try await circle.befriend(0, 1)
        let stadium = try await circle[0].createStadium(named: "Saha")
        try await subscribed(circle, 0, 1, stadium)
        try await circle[1].leaveStadium(stadium)
        try await circle[1].send("hâlâ buradayım", to: circle.ids[0])
        #expect(try await eventually { try await circle[0].messages(with: circle.ids[1]).last?.body == "hâlâ buradayım" })
        await circle.finish()
    }

    @Test func aSubscriberCanBecomeAContact() async throws {
        let circle = try await Circle(["Owner", "Subscriber"])
        let stadium = try await circle[0].createStadium(named: "Saha")
        try await subscribed(circle, 0, 1, stadium)
        _ = try await circle[1].accept(circle[0].invitation(), alias: "Sahip")
        #expect(try await circle[1].snapshot().chats.map(\.nickname) == ["Sahip"])
        #expect(try await eventually { try await circle[0].snapshot().chats.count == 1 })
        try await circle[1].send("merhaba", to: circle.ids[0])
        #expect(try await eventually { try await circle[0].messages(with: circle.ids[1]).last?.body == "merhaba" })
        await circle.finish()
    }

    @Test func invitationsAreChecked() async throws {
        let circle = try await Circle(["Owner", "Guest"])
        let stadium = try await circle[0].createStadium(named: "Saha")
        await #expect(throws: RoomFailure.noAddress) { try await circle[0].stadiumInvitation(stadium, addresses: ["lan://10.0.0.2:1"]) }
        let code = try await circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion])
        await #expect(throws: RoomFailure.ownInvitation) { try await circle[0].joinStadium(code) }
        let plain = try await circle[0].invitation(addresses: [syntheticOnion])
        await #expect(throws: RoomFailure.notAnInvitation) { try await circle[1].joinStadium(plain) }
        let foreign = RoomInvitation(id: stadium, name: "x", token: "t", creatorID: circle.ids[1]).stadiumCode(after: plain)
        await #expect(throws: RoomFailure.notAnInvitation) { try await circle[1].joinStadium(foreign) }
        let join = try await circle[1].joinStadium(code)
        #expect(try await circle[1].snapshot().pendingJoins == [join])
        try await circle[1].cancelJoin(join)
        #expect(try await circle[1].snapshot().pendingJoins.isEmpty)
        #expect(try await circle[1].look { try $0.contacts().isEmpty })
        await circle.finish()
    }

    @Test func theOfficialStadiumIsJoinedOnlyByChoice() async throws {
        let circle = try await Circle(["Official"])
        let guest = try await TestDevice(), stadium = try await circle[0].createStadium(named: "Resmî")
        let code = try await circle[0].stadiumInvitation(stadium, addresses: [syntheticOnion])
        let clock = guest.clock
        let session = try StadeSession(directory: guest.directory, deviceSecret: guest.secret, parameters: fastParameters, officialStadium: code) { clock.now }
        try await session.create(pin: SyntheticPin.current, nickname: "Guest")
        #expect(try await session.officialStadiumChoice() == nil)
        try await session.chooseOfficialStadium(false)
        try await session.joinOfficialStadiumIfNeeded()
        #expect(try await session.snapshot().pendingJoins.isEmpty)
        try await session.chooseOfficialStadium(true)
        #expect(try await session.snapshot().pendingJoins.map(\.id) == [stadium])
        let (near, far) = LoopbackConnection.pair()
        let expected = try await session.expectedPeer(circle.ids[0]), official = circle[0]
        let one = Task { try await session.serve(near, outbound: true, expecting: expected) }
        let two = Task { try await official.serve(far, outbound: false) }
        #expect(try await eventually { try await session.stadium(stadium)?.isOfficial == true })
        try await session.leaveStadium(stadium)
        #expect(try await session.officialStadiumChoice() == false)
        try await session.joinOfficialStadiumIfNeeded()
        #expect(try await session.snapshot().pendingJoins.isEmpty)
        #expect(try await session.stadium(stadium) == nil)
        await session.disconnect()
        await official.disconnect()
        _ = await (one.result, two.result)
        await session.lock()
        guest.remove()
        await circle.finish()
    }

    @Test func thePublishedOfficialCodeIsWellFormed() throws {
        let (handshake, room) = try #require(OfficialStadium.invitation.flatMap(RoomInvitation.stadium))
        guard case .success(let invitation) = Invitation.parse(handshake) else { return #expect(Bool(false)) }
        #expect(invitation.stadeID == room.creatorID && !invitation.addresses.isEmpty && !room.token.isEmpty)
    }

    @Test func aboutTextIsCleanedAndLimited() {
        #expect(StadiumBody.sanitizeAbout("  a\u{202e}\nb\u{7}  ") == "a\nb")
        #expect(StadiumBody.sanitizeAbout(String(repeating: "x", count: 400)).count == 300)
        #expect(StadiumBody("STDA::x") == nil && StadiumBody("STDC:a:-1") == nil && StadiumBody("STDM:a:1") == nil)
        #expect(StadiumBody("STDA:a:b:c") == .about(id: "a", text: "b:c"))
    }

    @Test func aBackupKeepsGroupsAndStadiums() async throws {
        let circle = try await Circle(["Owner", "Other"])
        try await circle.befriend(0, 1)
        let group = try await circle.group(0, [1])
        let stadium = try await circle[0].createStadium(named: "Saha")
        try await subscribed(circle, 0, 1, stadium)
        try await circle[1].send("grup", toGroup: group)
        #expect(try await eventually { try await circle.texts(0, group) == ["grup"] })
        try await circle[0].post("saha", toStadium: stadium)
        #expect(try await eventually { try await circle.posts(1, stadium) == ["saha"] })
        await circle.disconnectAll()
        try await circle[0].send("bekleyen", toGroup: group)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stadeios")
        defer { try? FileManager.default.removeItem(at: file) }
        let passphrase = UUID().uuidString, fresh = try await TestDevice()
        #expect(try await circle[0].exportBackup(to: file, passphrase: passphrase, pin: SyntheticPin.current) == .success)
        try await fresh.session.restoreBackup(from: file, passphrase: passphrase, pin: SyntheticPin.current)
        #expect(try await fresh.session.group(group) == circle[0].group(group))
        #expect(try await fresh.session.stadium(stadium) == circle[0].stadium(stadium))
        #expect(try await fresh.session.groupMessages(group) == circle[0].groupMessages(group))
        let (near, far) = LoopbackConnection.pair()
        let other = circle[1], expected = try await other.expectedPeer(circle.ids[0])
        let one = Task { try await other.serve(near, outbound: true, expecting: expected) }
        let two = Task { try await fresh.session.serve(far, outbound: false) }
        #expect(try await eventually { try await circle.texts(1, group).contains("bekleyen") })
        await fresh.session.disconnect()
        await other.disconnect()
        _ = await (one.result, two.result)
        await fresh.session.lock()
        fresh.remove()
        await circle.finish()
    }
}

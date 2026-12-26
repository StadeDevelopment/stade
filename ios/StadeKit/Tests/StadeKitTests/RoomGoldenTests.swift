import Foundation
import StadeCrypto
import Testing
@testable import StadeKit

private struct GoldenRooms: Decodable {
    struct Frame: Decodable {
        let messageId: String
        let timestamp: Int64
        let needs: [String]
        let payload: String
        let material: Hex
        let encoded: String
    }

    struct Roster: Decodable {
        let epoch: Int64
        let encoded: String
    }

    struct About: Decodable {
        let raw: String
        let clean: String
    }

    let owner: GoldenIdentity
    let member: GoldenIdentity
    let groupId: String
    let groupName: String
    let token: String
    let invite: String
    let frames: [Frame]
    let rosters: [Roster]
    let join: String
    let welcome: String
    let legacy: [String]
    let stadiumId: String
    let stadiumName: String
    let stadiumToken: String
    let stadiumInvite: String
    let stadiumWelcome: String
    let bodies: [String]
    let abouts: [About]
}

@Suite("Kotlin group and Stadium vectors")
struct RoomGoldenTests {
    private let golden: GoldenRooms = try! Golden.load("rooms")

    @Test func framesMatch() throws {
        let owner = try golden.owner.identity
        #expect(golden.frames.count == 7)
        for vector in golden.frames {
            let frame = try #require(GroupFrame(vector.encoded))
            #expect(frame.groupID == golden.groupId && frame.senderID == owner.id && frame.messageID == vector.messageId)
            #expect(frame.timestamp == vector.timestamp && frame.needsRelay == vector.needs && frame.payload == vector.payload)
            #expect(frame.signingMaterial == vector.material.data && frame.encoded == vector.encoded)
            #expect(GroupPayload(frame.payload).encoded == vector.payload)
            #expect(frame.isVerified(signingKey: owner.signing.publicKey, dsaKey: owner.dsa.publicKey, requiresPostQuantum: !vector.needs.isEmpty))
            let own = try GroupFrame.signed(
                by: owner, groupID: golden.groupId, messageID: vector.messageId, timestamp: vector.timestamp,
                needsRelay: vector.needs, payload: vector.payload
            )
            #expect(own.signature == frame.signature)
        }
    }

    @Test func rostersMatch() throws {
        let owner = try golden.owner.identity, member = try golden.member.identity
        for vector in golden.rosters {
            let roster = try #require(GroupRoster(vector.encoded))
            #expect(roster.epoch == vector.epoch && roster.name == golden.groupName && roster.isVerified(creatorID: owner.id))
            #expect(roster.entries.map(\.memberID) == [owner.id, member.id] && roster.entries.map(\.nickname) == [owner.nickname, "Bora"])
            #expect(roster.encoded == vector.encoded)
            let own = try GroupRoster.signed(by: owner, groupID: golden.groupId, epoch: vector.epoch, name: golden.groupName, entries: roster.entries)
            #expect(own.signature == roster.signature)
        }
        #expect(golden.rosters.map(\.epoch) == [0, 2])
    }

    @Test func codesAndRequestsMatch() throws {
        let owner = golden.owner.id, member = golden.member.id
        let group = RoomInvitation(id: golden.groupId, name: golden.groupName, token: golden.token, creatorID: owner)
        #expect(group.groupCode == golden.invite && RoomInvitation.group(golden.invite) == group)
        #expect(JoinRequest(id: golden.groupId, token: golden.token).encoded(GroupWire.join) == golden.join)
        let welcome = GroupWelcome(groupID: golden.groupId, name: golden.groupName, memberIDs: [owner, member])
        #expect(welcome.encoded.replacingOccurrences(of: golden.groupName, with: "") == golden.welcome.replacingOccurrences(of: golden.groupName, with: ""))
        #expect(GroupWelcome(golden.welcome)?.groupID == golden.groupId)
        let reaction = ControlBody.reaction(target: "target", adds: true, emoji: "\u{2764}\u{fe0f}")
        let legacy = [GroupPayload.message("selam"), .reaction(reaction), .leave, .kick(member)]
        #expect(legacy.map { $0.legacyBody(groupID: golden.groupId, senderID: owner) } == golden.legacy)
        let stadium = RoomInvitation(id: golden.stadiumId, name: golden.stadiumName, token: golden.stadiumToken, creatorID: owner)
        #expect(stadium.stadiumCode(after: "STADE2-X") == golden.stadiumInvite)
        #expect(try #require(RoomInvitation.stadium(golden.stadiumInvite)).room == stadium)
        let entered = StadiumBody.welcome(id: golden.stadiumId, count: 1, name: golden.stadiumName)
        #expect(StadiumBody(golden.stadiumWelcome) == entered && entered.encoded == golden.stadiumWelcome)
    }

    @Test func mediaAndProfileBodiesMatch() throws {
        let own = [
            try OutgoingContent.voice(opus: Data([1, 2, 0xfd]), milliseconds: 1500).body,
            try OutgoingContent.video(Data([4, 5]), caption: "açıklama").body, try OutgoingContent.video(Data([4])).body,
            try OutgoingContent.sticker(Data([9, 8])).body, ProfileBody.avatar(Data([7, 7, 7])), ProfileBody.avatar(nil),
            ProfileBody.profile(bio: "kısa\nbiyografi", status: "busy!"), ProfileBody.typing(true), ProfileBody.typing(false)
        ]
        #expect(own == golden.bodies)
        for sample in golden.abouts { #expect(StadiumBody.sanitizeAbout(sample.raw) == sample.clean) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STADE_EXPORT_DIR"] != nil))
    func writesRoomsForKotlin() throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["STADE_EXPORT_DIR"]))
        let owner = try LocalIdentity.generate(nickname: "Ayşe 🧅", createdAt: 0), member = try LocalIdentity.generate(nickname: "Bora", createdAt: 0)
        let group = String(repeating: "5a", count: 16)
        let reaction = ControlBody.reaction(target: "t", adds: false, emoji: "👍")
        let payloads: [(GroupPayload, [String])] = [
            (.message("merhaba"), []), (.message("satır:\n🧅"), [member.id]), (.message(MessageBody.reply(to: "t", "yanıt")), []),
            (.reaction(reaction), []), (.leave, [member.id, "STADE-0000-0000-0000"]), (.kick(member.id), []), (.receipt("t"), [member.id])
        ]
        let frames: [[String: Any]] = try payloads.enumerated().map { index, item in
            let frame = try GroupFrame.signed(
                by: owner, groupID: group, messageID: "swift-\(index)", timestamp: Int64(index), needsRelay: item.1, payload: item.0.encoded
            )
            return ["encoded": frame.encoded, "payload": frame.payload, "needs": item.1]
        }
        let roster = try GroupRoster.signed(by: owner, groupID: group, epoch: 4, name: "Yeşil: Vadi", entries: [owner.rosterEntry, member.rosterEntry])
        let room = RoomInvitation(id: group, name: "Yeşil: Vadi", token: "token", creatorID: owner.id)
        let stadium = RoomInvitation(id: "stadium", name: "Saha ş", token: "token", creatorID: owner.id)
        let export: [String: Any] = [
            "ownerId": owner.id, "groupId": group, "groupName": "Yeşil: Vadi", "token": "token", "epoch": 4, "roster": roster.encoded,
            "members": [owner.id, member.id], "frames": frames, "invite": room.groupCode, "stadiumInvite": stadium.stadiumCode(after: "STADE2-X"),
            "stadiumWelcome": StadiumBody.welcome(id: "stadium", count: 1, name: "Saha ş").encoded,
            "stadiumAbout": StadiumBody.about(id: "stadium", text: "ilk\nikinci").encoded, "stadiumCount": StadiumBody.count(id: "stadium", count: 7).encoded
        ]
        try JSONSerialization.data(withJSONObject: export).write(to: directory.appendingPathComponent("swift-rooms.json"))
    }
}

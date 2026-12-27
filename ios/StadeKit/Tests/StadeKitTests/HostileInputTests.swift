import Foundation
import StadeCrypto
import Testing
@testable import StadeKit

@Suite("Values chosen by a peer")
struct HostileInputTests {
    private static let extremes = [Int64.min, 1, .max, -1, .max - 1]

    private func acquaintance() async throws -> (device: TestDevice, peer: String) {
        let device = try await TestDevice("Ayşe"), other = try await TestDevice("Bora")
        defer { other.remove() }
        return (device, try await device.session.accept(other.session.invitation(), alias: "").contactID)
    }

    @Test func directTimesStayInOrderAndNearThePresent() async throws {
        let (device, peer) = try await acquaintance()
        defer { device.remove() }
        for time in Self.extremes { try await device.session.inject("synthetic", at: time, from: peer) }
        try await device.session.send("own", to: peer)
        let times = try await device.session.messages(with: peer).map(\.timestamp)
        #expect(times.count == Self.extremes.count + 1)
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
        #expect(times.allSatisfy { $0 >= 0 && $0 <= device.clock.now + 1000 })
    }

    @Test func aStoredExtremeTimeDoesNotStopTheNextMessage() async throws {
        let (device, peer) = try await acquaintance()
        defer { device.remove() }
        try await device.session.edit {
            try $0.save(ChatMessage(id: "old", contactID: peer, body: "old", timestamp: .max, state: .received))
        }
        try await device.session.inject("next", at: 5, from: peer)
        try await device.session.send("own", to: peer)
        let times = try await device.session.messages(with: peer).dropFirst().map(\.timestamp)
        #expect(times.count == 2 && times[0] <= device.clock.now && times[0] < times[1])
    }

    @Test func aSlightlyFastClockKeepsItsTime() async throws {
        let (device, peer) = try await acquaintance()
        defer { device.remove() }
        let ahead = device.clock.now + 60_000
        try await device.session.inject("synthetic", at: ahead, from: peer)
        #expect(try await device.session.messages(with: peer).map(\.timestamp) == [ahead])
    }

    @Test func roomTimesStayNearThePresent() async throws {
        let circle = try await Circle(["Ayşe", "Bora"])
        defer { circle.remove() }
        try await circle.befriend(0, 1)
        let group = try await circle.group(0, [1])
        let stadium = "synthetic-stadium", creator = circle.ids[0]
        try await circle[1].edit {
            try $0.save(StadiumRecord(id: stadium, name: "Saha", creatorID: creator, isOwner: false, token: "", createdAt: 1))
        }
        for (index, time) in Self.extremes.enumerated() {
            let frame = try await circle[0].look {
                try GroupFrame.signed(by: $0.owner, groupID: group, messageID: "m\(index)", timestamp: time, needsRelay: [], payload: "x")
            }
            try await circle[1].inject(frame.encoded, id: "m\(index)", at: time, from: creator)
            try await circle[1].inject(StadiumBody.message(id: stadium, count: .max, body: "x").encoded, id: "s\(index)", at: time, from: creator)
        }
        let now = circle.devices[1].clock.now
        let times = try await circle[1].groupMessages(group).map(\.timestamp) + circle[1].stadiumMessages(stadium).map(\.timestamp)
        #expect(times.count == Self.extremes.count * 2 && times.allSatisfy { $0 >= 0 && $0 <= now })
        await circle.finish()
    }

    @Test func closenessNeverOverflows() {
        #expect(!ChatText.isClose(1, after: .min) && !ChatText.isClose(.min, after: 1) && !ChatText.isClose(.max, after: -1))
        #expect(ChatText.isClose(60_000, after: 1) && !ChatText.isClose(60_001, after: 1) && ChatText.isClose(1, after: 5))
    }

    @Test func anExtremeRosterEpochIsRefused() async throws {
        let circle = try await Circle(["Ayşe", "Bora"])
        defer { circle.remove() }
        try await circle.befriend(0, 1)
        let group = try await circle.group(0, [1])
        let before = try await circle[1].group(group)?.epoch
        let roster = try await circle[0].look {
            try GroupRoster.signed(by: $0.owner, groupID: group, epoch: .max, name: "x", entries: $0.members(of: group).compactMap(\.entry))
        }
        try await circle[1].inject(roster.encoded, from: circle.ids[0])
        #expect(try await circle[1].group(group)?.epoch == before)
        await circle.finish()
    }

    @Test func aStoredExtremeEpochSurvivesAMembershipChange() async throws {
        let circle = try await Circle(["Ayşe", "Bora", "Can"])
        defer { circle.remove() }
        try await circle.befriend(0, 1)
        try await circle.befriend(0, 2)
        let group = try await circle.group(0, [1, 2]), kicked = circle.ids[2]
        await circle.disconnectAll()
        for index in [0, 1] {
            try await circle[index].edit {
                var record = try #require(try $0.group(group))
                record.epoch = .max
                try $0.save(record)
            }
        }
        let frame = try await circle[0].look {
            try GroupFrame.signed(by: $0.owner, groupID: group, messageID: "k", timestamp: 1, needsRelay: [], payload: GroupPayload.kick(kicked).encoded)
        }
        try await circle[1].inject(frame.encoded, id: "k", from: circle.ids[0])
        #expect(try await !circle.members(1, group).contains(kicked))
        try await circle[0].removeMember(kicked, fromGroup: group)
        #expect(try await !circle.members(0, group).contains(kicked))
        await circle.finish()
    }

    @Test func anOversizedReactionIsNotKept() async throws {
        let (device, peer) = try await acquaintance()
        defer { device.remove() }
        try await device.session.inject("target", id: "target", from: peer)
        let long = String(repeating: "\u{1}", count: 100_000), family = "👩🏽‍❤️‍💋‍👨🏿"
        try await device.session.inject(ControlBody.reaction(target: "target", adds: true, emoji: family).encoded, from: peer)
        try await device.session.inject(ControlBody.reaction(target: "target", adds: true, emoji: long).encoded, from: peer)
        #expect(try await device.session.messages(with: peer).first?.peerReaction == family)
    }

    @Test func theFirstQueuedMessageLeavesEvenIfALaterRecordCannotBeRead() async throws {
        let pair = try await LinkedPair()
        try await pair.settled()
        let peer = pair.bobID
        try await pair.alice.session.edit { storage in
            let contact = try #require(try storage.contact(peer))
            var ratchet = try #require(try storage.ratchet(for: contact))
            let associated = try MessageEnvelope.associatedData(
                storage.owner.signing.publicKey, contact.identity.signing, messageID: "first", timestamp: 1
            )
            let frame = try ratchet.encrypt(Data("first".utf8), associatedData: associated)
            try storage.save(OutgoingRecord(messageID: "first", timestamp: 1, frame: frame), to: peer)
            try storage.save(ratchet, for: peer)
            try storage.records.put(.outgoing, id: SessionStorage.join(peer, "later"), parent: peer, Data("synthetic".utf8))
        }
        await pair.alice.session.offerOutgoing(to: peer)
        #expect(try await eventually { try await pair.bob.session.messages(with: pair.aliceID).map(\.content.content) == ["first"] })
        await pair.close()
    }

    @Test func overlappingOffersSendEachItemOnceAndInOrder() async throws {
        let pair = try await LinkedPair()
        try await pair.settled()
        let alice = pair.alice.session, peer = pair.bobID, texts = (0..<40).map { "message \($0)" }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { for text in texts { try? await alice.send(text, to: peer) } }
            for _ in 0..<8 { group.addTask { for _ in 0..<20 { await alice.offerOutgoing(to: peer) } } }
        }
        try await pair.settled()
        #expect(try await pair.bob.session.messages(with: pair.aliceID).map(\.content.content) == texts)
        let ids = pair.wires.0.sent.compactMap(MessageEnvelope.init(record:)).map(\.messageID)
        let stored = try await alice.messages(with: peer).map(\.id)
        #expect(ids.count == Set(ids).count && ids.filter(stored.contains) == stored)
        await pair.close()
    }

    @Test func aLateMessageDoesNotSinkTheChat() async throws {
        let (device, peer) = try await acquaintance()
        defer { device.remove() }
        try await device.session.send("noon", to: peer)
        let before = try #require(try await device.session.snapshot().chats.first).lastActivity
        try await device.session.inject("yesterday", at: before - 86_400_000, from: peer)
        let chat = try #require(try await device.session.snapshot().chats.first)
        #expect(chat.lastActivity > before && chat.preview?.text == "yesterday")
    }

    @Test func waitingReactionsDoNotHideTheLastMessage() async throws {
        let (device, peer) = try await acquaintance()
        defer { device.remove() }
        device.clock.advance(seconds: 60)
        try await device.session.inject("target", id: "target", at: device.clock.now, from: peer)
        for _ in 0..<30 { try await device.session.react(with: "👍", to: "target", in: peer) }
        let chat = try #require(try await device.session.snapshot().chats.first)
        #expect(chat.preview?.text == "target" && chat.lastActivity == device.clock.now)
    }

    @Test func aBiometricUnlockForgetsEarlierWrongPins() async throws {
        let device = try await TestDevice("Ayşe")
        defer { device.remove() }
        let key = try #require(try await device.session.confirm(pin: SyntheticPin.current).dataKey)
        let full = await device.session.attemptsBeforeLockout
        await device.session.lock()
        #expect(try await device.session.unlock(pin: SyntheticPin.wrong) == .wrong)
        #expect(try await device.session.unlock(dataKey: SecretBytes(copying: Data(count: 32))) == .wrong)
        #expect(await device.session.attemptsBeforeLockout == full - 1)
        #expect(try await device.session.unlock(dataKey: key) == .success)
        #expect(await device.session.attemptsBeforeLockout == full)
    }
}

extension ChatHardeningTests {
    @Test func aBackupHoldsTheLargestTextAPeerCanSend() async throws {
        let (device, other) = (try await TestDevice("Ayşe"), try await TestDevice("Bora"))
        let fresh = try await TestDevice()
        let passphrase = UUID().uuidString
        let peer = try await device.session.accept(other.session.invitation(), alias: "").contactID
        let backup = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stadeios")
        defer { device.remove(); other.remove(); fresh.remove(); try? FileManager.default.removeItem(at: backup) }
        let body = String(repeating: "\u{1}", count: WireRecord.maximumPayload)
        try await device.session.inject(body, from: peer)
        try await device.session.inject("after", from: peer)
        #expect(try await device.session.exportBackup(to: backup, passphrase: passphrase, pin: SyntheticPin.current) == .success)
        _ = try BackupFile.verify(backup, passphrase: passphrase)
        try await fresh.session.restoreBackup(from: backup, passphrase: passphrase, pin: SyntheticPin.replacement)
        let restored = try await fresh.session.allRecords(with: peer).map(\.body)
        #expect(restored.count == 2 && restored.first == body && restored.last == "after")
    }

    @Test func aBackupRefusesARecordItCouldNotReadBack() throws {
        let backup = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stadeios")
        defer { try? FileManager.default.removeItem(at: backup) }
        let writer = try BackupWriter(backup, passphrase: UUID().uuidString, parameters: fastParameters)
        defer { writer.close() }
        let contents = Data(count: BackupItem.maximumLength + 1)
        #expect(throws: BackupFailure.damaged) { try writer.append(BackupItem(kind: .message, contents: contents)) }
    }
}

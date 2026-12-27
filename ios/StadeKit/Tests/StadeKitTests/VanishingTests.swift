import Foundation
import Testing
@testable import StadeKit

struct LinkedPair {
    let alice: TestDevice
    let bob: TestDevice
    let aliceID: String
    let bobID: String
    let wires: (LoopbackConnection, LoopbackConnection)
    let tasks: [Task<Void, any Error>]

    init() async throws {
        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob")
        (self.alice, self.bob) = (alice, bob)
        bobID = try await alice.session.accept(bob.session.invitation(), alias: "").contactID
        aliceID = try await bob.session.accept(alice.session.invitation(), alias: "").contactID
        let wires = LoopbackConnection.pair()
        self.wires = wires
        tasks = [
            Task { try await alice.session.serve(wires.0, outbound: true, stepLimit: .seconds(10)) },
            Task { try await bob.session.serve(wires.1, outbound: false, stepLimit: .seconds(10)) }
        ]
        let bobID = bobID, aliceID = aliceID
        let ready = try await eventually {
            let first = try await alice.session.contact(bobID)?.isConnected, second = try await bob.session.contact(aliceID)?.isConnected
            return first == true && second == true
        }
        #expect(ready)
    }

    func settled() async throws {
        let done = try await eventually {
            let first = try await alice.session.pendingRecords(with: bobID), second = try await bob.session.pendingRecords(with: aliceID)
            return first == 0 && second == 0
        }
        #expect(done)
    }

    func close() async {
        await wires.0.close()
        for task in tasks { _ = await task.result }
        alice.remove()
        bob.remove()
    }
}

extension StadeSession {
    func pendingRecords(with contactID: String) throws -> Int { try stored().outgoing(to: contactID).count }
    func allRecords(with contactID: String) throws -> [ChatMessage] { try stored().messages(with: contactID) }

    func receiveForTest(_ body: String, from contactID: String) throws {
        let storage = try stored()
        var contact = try #require(try storage.contact(contactID))
        let envelope = MessageEnvelope(messageID: UUID().uuidString, timestamp: 1, ratchetFrame: Data())
        try storage.records.transaction { try apply(body, envelope, from: &contact, in: storage) }
    }
}

@Suite("Replies, reactions and vanishing messages")
struct RichMessageTests {
    @Test func repliesAndReactionsArriveAndStayInSync() async throws {
        let pair = try await LinkedPair()
        try await pair.alice.session.send("one", to: pair.bobID)
        try await pair.settled()
        let original = try #require(try await pair.bob.session.messages(with: pair.aliceID).first)
        try await pair.bob.session.send("answer 🧅", to: pair.aliceID, replyingTo: original.id)
        try await pair.bob.session.react(with: "❤️", to: original.id, in: pair.aliceID)
        try await pair.alice.session.react(with: "👍", to: original.id, in: pair.bobID)
        try await pair.settled()
        var received = try await pair.alice.session.messages(with: pair.bobID)
        #expect(received.map(\.content.content) == ["one", "answer 🧅"])
        #expect(received[1].content.replyTo == original.id)
        #expect(received[0].peerReaction == "❤️" && received[0].ownReaction == "👍")
        #expect(try await pair.bob.session.messages(with: pair.aliceID)[0].peerReaction == "👍")
        try await pair.bob.session.react(with: "😂", to: original.id, in: pair.aliceID)
        try await pair.settled()
        #expect(try await pair.alice.session.messages(with: pair.bobID)[0].peerReaction == "😂")
        try await pair.bob.session.react(with: "😂", to: original.id, in: pair.aliceID)
        try await pair.settled()
        received = try await pair.alice.session.messages(with: pair.bobID)
        #expect(received[0].peerReaction == nil && received[0].ownReaction == "👍")
        #expect(try await pair.alice.session.allRecords(with: pair.bobID).count == 2)
        #expect(try await pair.alice.session.snapshot().unread == 1)
        #expect(try await pair.alice.session.snapshot().chats[0].preview?.text == "answer 🧅")
        await #expect(throws: MessageFailure.unknownMessage) {
            try await pair.alice.session.send("a", to: pair.bobID, replyingTo: "missing")
        }
        await #expect(throws: MessageFailure.unknownMessage) {
            try await pair.alice.session.react(with: "👍", to: "missing", in: pair.bobID)
        }
        await pair.close()
    }

    @Test func reactionsWrittenOfflineAreSentLater() async throws {
        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob")
        defer { alice.remove(); bob.remove() }
        let bobID = try await alice.session.accept(bob.session.invitation(), alias: "").contactID
        let aliceID = try await bob.session.accept(alice.session.invitation(), alias: "").contactID
        try await alice.session.send("first", to: bobID)
        let id = try #require(try await alice.session.messages(with: bobID).first?.id)
        try await alice.session.react(with: "👍", to: id, in: bobID)
        #expect(try await alice.session.messages(with: bobID).count == 1)
        let wires = LoopbackConnection.pair()
        let tasks = [
            Task { try await alice.session.serve(wires.0, outbound: true, stepLimit: .seconds(10)) },
            Task { try await bob.session.serve(wires.1, outbound: false, stepLimit: .seconds(10)) }
        ]
        let arrived = try await eventually { try await bob.session.messages(with: aliceID).first?.peerReaction == "👍" }
        #expect(arrived)
        await wires.0.close()
        for task in tasks { _ = await task.result }
    }

    @Test func vanishingMessagesDisappearOnBothSides() async throws {
        let pair = try await LinkedPair()
        let half = VanishDuration.options[0]
        try await pair.alice.session.send("stays", to: pair.bobID)
        try await pair.alice.session.startVanishing(in: pair.bobID, for: half)
        try await pair.alice.session.send("goes", to: pair.bobID)
        try await pair.settled()
        let deadline = pair.alice.clock.now + half
        #expect(try await pair.bob.session.conversation(with: pair.aliceID).vanishing?.deadline == deadline)
        try await pair.bob.session.send("goes too", to: pair.aliceID)
        try await pair.settled()
        let shown = try await pair.alice.session.messages(with: pair.bobID)
        #expect(shown.map(\.body) == ["stays", "goes", "goes too"] && shown.map(\.vanishes) == [false, true, true])
        #expect(try await pair.bob.session.snapshot().unread == 2)
        for device in [pair.alice, pair.bob] { device.clock.advance(seconds: half / 1000) }
        #expect(try await pair.alice.session.conversation(with: pair.bobID).messages.map(\.body) == ["stays"])
        #expect(try await pair.alice.session.conversation(with: pair.bobID).vanishing == nil)
        #expect(try await pair.bob.session.snapshot().unread == 1)
        #expect(try await pair.bob.session.allRecords(with: pair.aliceID).map(\.body) == ["stays"])
        await pair.close()
    }

    @Test func turningVanishingOffDeletesAtOnceOnBothSides() async throws {
        let pair = try await LinkedPair()
        try await pair.alice.session.startVanishing(in: pair.bobID, for: VanishDuration.options[4])
        try await pair.alice.session.send("goes", to: pair.bobID)
        try await pair.settled()
        #expect(try await pair.bob.session.messages(with: pair.aliceID).count == 1)
        try await pair.bob.session.stopVanishing(in: pair.aliceID)
        try await pair.settled()
        #expect(try await pair.alice.session.conversation(with: pair.bobID) == Conversation())
        #expect(try await pair.bob.session.conversation(with: pair.aliceID) == Conversation())
        try await pair.alice.session.send("stays", to: pair.bobID)
        try await pair.settled()
        #expect(try await pair.bob.session.messages(with: pair.aliceID).map(\.vanishes) == [false])
        await #expect(throws: MessageFailure.invalidDuration) { try await pair.alice.session.startVanishing(in: pair.bobID, for: 1) }
        await pair.close()
    }

    @Test func anExpiredMessageIsNeverSentOrShown() async throws {
        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob")
        defer { alice.remove(); bob.remove() }
        let bobID = try await alice.session.accept(bob.session.invitation(), alias: "").contactID
        try await alice.session.startVanishing(in: bobID, for: VanishDuration.options[0])
        try await alice.session.send("goes", to: bobID)
        await alice.session.lock()
        alice.clock.advance(seconds: VanishDuration.options[0] / 1000)
        #expect(try await alice.session.unlock(pin: SyntheticPin.current) == .success)
        #expect(try await alice.session.allRecords(with: bobID).allSatisfy { $0.content.kind == .control })
        #expect(try await alice.session.conversation(with: bobID) == Conversation())
    }

    @Test func hostileControlValuesAreIgnored() async throws {
        let device = try await TestDevice("Alice"), peer = try await TestDevice("Bob")
        defer { device.remove(); peer.remove() }
        let id = try await device.session.accept(peer.session.invitation(), alias: "").contactID
        let now = device.clock.now, day = VanishDuration.maximum
        for body in [
            "STADE_VST_V1:a:9223372036854775807:-1", "STADE_VST_V1:a:9223372036854775807:0", "STADE_VST_V1:a:\(now):\(day + 1)", "STADE_VST_V1:a:\(now - day):\(day)",
            "STADE_VST_V1:a:-9223372036854775808:-1", "STADE_VCL_V1:unknown", "STADE_RXN_V1:7:missingA👍", "STADE_RXN_V1:9:x",
            "STADE_TYP_V1:1", "\u{2}GRP2:x", VanishMark(sessionID: "s", deadline: .min).wrap("a"),
            VanishMark(sessionID: "s", deadline: now).wrap("a")
        ] {
            try await device.session.receiveForTest(body, from: id)
        }
        #expect(try await device.session.conversation(with: id) == Conversation())
        #expect(try await device.session.allRecords(with: id).isEmpty)
        try await device.session.receiveForTest(VanishMark(sessionID: "s", deadline: now + day).wrap("shown"), from: id)
        try await device.session.receiveForTest("STADE_VTG_V1:9:broken", from: id)
        let conversation = try await device.session.conversation(with: id)
        #expect(conversation.vanishing?.id == "s")
        #expect(conversation.messages.map(\.content.kind) == [.text, .unsupported])
        #expect(conversation.messages[0].body == "shown" && conversation.messages[0].vanishes)
    }

    @Test(arguments: [60_000, 400 * VanishDuration.maximum, .max / 2, .max])
    func aPeerClockThatRunsAheadCannotStretchASession(ahead: Int64) async throws {
        let device = try await TestDevice("Alice"), peer = try await TestDevice("Bob")
        defer { device.remove(); peer.remove() }
        let id = try await device.session.accept(peer.session.invitation(), alias: "").contactID
        let now = device.clock.now, hour = VanishDuration.options[1], day = VanishDuration.maximum
        let start = ahead > .max - now ? Int64.max : now + ahead
        try await device.session.receiveForTest("STADE_VST_V1:a:\(start):\(hour)", from: id)
        #expect(try await device.session.conversation(with: id).vanishing?.deadline == now + hour)
        try await device.session.receiveForTest("STADE_VCL_V1:a", from: id)
        let deadline = start > .max - day ? Int64.max : start + day
        try await device.session.receiveForTest(VanishMark(sessionID: "s", deadline: deadline).wrap("kept"), from: id)
        let conversation = try await device.session.conversation(with: id)
        #expect(conversation.vanishing?.deadline == now + day)
        #expect(conversation.messages.map(\.body) == ["kept"])
    }

    @Test func deletingAContactEndsItsVanishingSession() async throws {
        let device = try await TestDevice("Alice"), peer = try await TestDevice("Bob")
        defer { device.remove(); peer.remove() }
        let code = try await peer.session.invitation()
        let id = try await device.session.accept(code, alias: "").contactID
        try await device.session.startVanishing(in: id, for: VanishDuration.options[1])
        try await device.session.removeContact(id)
        _ = try await device.session.accept(code, alias: "")
        #expect(try await device.session.conversation(with: id) == Conversation())
    }
}

@Suite("Control bodies against the Kotlin product")
struct ControlGoldenTests {
    struct Vectors: Decodable {
        struct Reaction: Decodable { let target: String, adds: Bool, emoji: String }
        struct Start: Decodable { let id: String, startedAt: Int64, duration: Int64 }
        struct Tag: Decodable { let id: String, deadline: Int64, inner: String }
        struct Reply: Decodable { let target: String, inner: String }
        struct Case: Decodable { let body: String, reaction: Reaction?, start: Start?, cancel: String?, tag: Tag?, reply: Reply? }
        let cases: [Case]
    }

    @Test func everyControlBodyMatchesKotlin() throws {
        let vectors: Vectors = try Golden.load("controls")
        #expect(vectors.cases.count == 34)
        for value in vectors.cases {
            var expected: ControlBody?
            if let reaction = value.reaction { expected = .reaction(target: reaction.target, adds: reaction.adds, emoji: reaction.emoji) }
            if let start = value.start { expected = .vanishStart(id: start.id, startedAt: start.startedAt, duration: start.duration) }
            if let cancel = value.cancel { expected = .vanishCancel(id: cancel) }
            #expect(ControlBody(value.body) == expected, "\(value.body)")
            let tag = VanishMark.unwrap(value.body)
            #expect(tag?.mark == value.tag.map { VanishMark(sessionID: $0.id, deadline: $0.deadline) }, "\(value.body)")
            #expect(tag?.inner == value.tag?.inner)
            let reply = MessageBody(value.body)
            #expect(reply.replyTo == value.reply?.target)
            if let inner = value.reply?.inner { #expect(reply.content == inner) }
            if value.body.contains(":+3:") { continue }
            if let expected { #expect(expected.encoded == value.body) }
            if let tag { #expect(tag.mark.wrap(tag.inner) == value.body) }
            if let reply = value.reply { #expect(MessageBody.reply(to: reply.target, reply.inner) == value.body) }
        }
    }
}

import Foundation
import Testing
@testable import StadeKit

private actor KotlinServer {
    private let directory: URL
    private var index = 0

    init(directory: URL) { self.directory = directory }

    func callAsFunction(_ words: String...) async throws -> String {
        let current = index
        index += 1
        try Data(words.joined(separator: "\u{1d}").utf8).write(to: directory.appendingPathComponent("request-\(current)"), options: .atomic)
        let answer = directory.appendingPathComponent("answer-\(current)")
        for _ in 0..<(current == 0 ? 60_000 : 6_000) {
            if let text = try? String(contentsOf: answer, encoding: .utf8) {
                if text.hasPrefix("error:") { Issue.record("Kotlin \(words.prefix(2)): \(text.prefix(300))") }
                return text
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ProtocolFailure.timedOut
    }
}

private final class LiveSwift: @unchecked Sendable {
    let device: TestDevice
    let session: StadeSession
    let transport: LocalTransport
    let id: String
    let address: String
    private var server: Task<Void, Never>?

    init(_ name: String, port: UInt16) async throws {
        device = try await TestDevice(name)
        session = device.session
        id = try await device.identity.stadeID
        address = "lan://127.0.0.1:\(port)"
        transport = LocalTransport(port: port, loopbackOnly: true)
        let incoming = try await transport.start(), session = session, address = address
        server = Task {
            for await connection in incoming { Task { try? await session.serve(connection, outbound: false, addresses: [address]) } }
        }
    }

    func dial(_ peer: String, at target: String) async throws {
        let expected = try await session.expectedPeer(peer), wire = try await transport.connect(to: target)
        let session = session, address = address
        Task { try? await session.serve(wire, outbound: true, expecting: expected, addresses: [address]) }
    }

    func stop() async {
        await session.lock()
        await transport.stop()
        await server?.value
        device.remove()
    }
}

@Suite("Live rooms with the Kotlin product")
struct RoomLiveTests {
    static let directory = ProcessInfo.processInfo.environment["STADE_ROOMS_DIR"].map { URL(fileURLWithPath: $0) }

    private func soon(_ condition: () async throws -> Bool) async throws -> Bool {
        for _ in 0..<600 {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    private struct KotlinMessage {
        let id: String
        let sender: String
        let type: String
        let reply: String
        let text: String

        static func parse(_ text: String) -> [KotlinMessage] {
            text.split(separator: "\u{1e}").map { line in
                let parts = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
                return KotlinMessage(id: parts[0], sender: parts[1], type: parts[2], reply: parts[3], text: parts[4])
            }
        }
    }

    @Test(.enabled(if: directory != nil))
    func groupsAndStadiumsWorkWithKotlin() async throws {
        let kotlin = KotlinServer(directory: try #require(Self.directory))
        let ka = "A", kb = "B", kc = "C"
        let kaID = try await kotlin("start", ka, "47621"), kbID = try await kotlin("start", kb, "47622")
        let kcID = try await kotlin("start", kc, "47623")
        let kaAddress = "lan://127.0.0.1:47621", kbAddress = "lan://127.0.0.1:47622"
        let sa = try await LiveSwift("SwiftA", port: 47_631), sb = try await LiveSwift("SwiftB", port: 47_632)
        let sc = try await LiveSwift("SwiftC", port: 47_633)
        let names = [kaID: ka, kbID: kb, kcID: kc], swifts = [sa.id: sa.session, sb.id: sb.session, sc.id: sc.session]

        func members(_ person: String, _ group: String) async throws -> Set<String> {
            if let session = swifts[person] { return Set(try await session.group(group)?.members.map(\.id) ?? []) }
            return Set(try await kotlin("members", names[person]!, group).split(separator: ",").map(String.init))
        }
        func texts(_ person: String, _ group: String) async throws -> [String] {
            if let session = swifts[person] { return try await session.groupMessages(group).map(\.content.content) }
            return KotlinMessage.parse(try await kotlin("texts", names[person]!, group)).map(\.text)
        }
        func epoch(_ person: String, _ group: String) async throws -> Int64 {
            if let session = swifts[person] { return try await session.group(group)?.epoch ?? -1 }
            return Int64(try await kotlin("epoch", names[person]!, group)) ?? -2
        }
        func say(_ text: String, as person: String, _ group: String) async throws {
            if let session = swifts[person] { return try await session.send(text, toGroup: group) }
            #expect(try await kotlin("send", names[person]!, group, text) == "true")
        }
        func everyoneHears(_ text: String, from person: String, in group: String, _ people: [String]) async throws {
            try await say(text, as: person, group)
            for listener in people { #expect(try await soon { try await texts(listener, group).count(where: { $0 == text }) == 1 }, "\(listener) \(text)") }
        }
        func everyoneSees(_ people: [String], in group: String) async throws {
            for person in people { #expect(try await soon { try await members(person, group) == Set(people) }, "\(person)") }
        }
        func befriend(_ person: LiveSwift, _ name: String, _ id: String, _ address: String) async throws {
            _ = try await kotlin("window", name, "open")
            _ = try await person.session.accept(kotlin("invite", name), alias: "")
            try await person.dial(id, at: address)
            #expect(try await soon { try await kotlin("connected", name, person.id) == "true" })
            #expect(try await soon { try await person.session.contact(id)?.isConnected == true })
            _ = try await kotlin("window", name, "closed")
        }

        try await befriend(sa, ka, kaID, kaAddress)
        try await befriend(sb, ka, kaID, kaAddress)
        try await befriend(sa, kb, kbID, kbAddress)
        _ = try await kotlin("window", ka, "open")
        _ = try await kotlin("accept", kb, try await kotlin("invite", ka))
        #expect(try await soon { try await kotlin("connected", ka, kbID) == "true" })
        _ = try await kotlin("window", ka, "closed")

        let everyone = [kaID, kbID, sa.id, sb.id]
        let first = try await kotlin("createGroup", ka, "Kotlin kurdu")
        for id in [kbID, sa.id, sb.id] { _ = try await kotlin("inviteGroup", ka, first, id) }
        try await everyoneSees(everyone, in: first)
        #expect(try await sa.session.group(first)?.name == "Kotlin kurdu")
        for (index, person) in everyone.enumerated() { try await everyoneHears("ilk tur \(index) 🧅", from: person, in: first, everyone) }
        #expect(try await soon { try await sa.session.groupMessages(first).first { $0.isOutgoing }?.deliveredCount == 3 })
        for (writer, text) in [(sa.id, "STADE_TYP_V1:1"), (sa.id, "\u{2}GRPK:" + first + ":" + sb.id), (sb.id, "GRPR:x")] {
            try await say(text, as: writer, first)
            for listener in everyone {
                let shown = swifts[listener] == nil ? "\u{200B}" + text : text
                #expect(try await soon { try await texts(listener, first).contains(shown) }, "\(listener) \(text)")
            }
        }
        try await everyoneSees(everyone, in: first)
        let own = try #require(try await sa.session.groupMessages(first).first { $0.isOutgoing })
        #expect(try await kotlin("send", kb, first, "yanıt", own.id) == "true")
        #expect(try await soon { try await sa.session.groupMessages(first).contains { $0.content.replyTo == own.id && $0.content.content == "yanıt" } })
        _ = try await kotlin("react", ka, first, own.id, "❤️")
        #expect(try await soon { try await sa.session.groupMessages(first).first { $0.id == own.id }?.reactions == [Reaction(memberID: kaID, emoji: "❤️")] })
        try await sb.session.react(with: "👍", toGroupMessage: own.id)
        #expect(try await soon { try await kotlin("reactions", kb, own.id).contains(sb.id + ":👍") })
        #expect(try await kotlin("voice", ka, first) == "true")
        #expect(try await soon { try await sb.session.groupMessages(first).contains { $0.content.kind == .voice } })
        try await sa.session.send(.voice(opus: Data([1, 2, 3]), milliseconds: 2000), toGroup: first)
        #expect(try await soon { KotlinMessage.parse(try await kotlin("texts", kb, first)).contains { $0.type == "VOICE" && $0.sender == sa.id } })

        #expect(try await kotlin("kick", ka, first, kbID) == "true")
        #expect(try await soon { try await members(kbID, first).isEmpty })
        try await everyoneSees([kaID, sa.id, sb.id], in: first)
        for person in [sa.id, sb.id] { #expect(try await epoch(person, first) == epoch(kaID, first)) }
        try await everyoneHears("çıkarmadan sonra", from: sa.id, in: first, [kaID, sa.id, sb.id])
        #expect(try await texts(kbID, first).isEmpty)
        try await sb.session.leaveGroup(first)
        try await everyoneSees([kaID, sa.id], in: first)
        #expect(try await soon { try await epoch(sa.id, first) == epoch(kaID, first) })
        try await everyoneHears("ayrılıktan sonra", from: kaID, in: first, [kaID, sa.id])

        await sa.session.disconnect()
        #expect(try await soon { try await kotlin("connected", ka, sa.id) == "false" })
        try await sa.session.send("eski oturumda mühürlendi", toGroup: first)
        try await sa.session.edit { storage in
            var contact = try #require(try storage.contact(kaID))
            contact.hasSession = false
            try storage.save(contact)
        }
        _ = try await kotlin("dial", ka, sa.address, sa.id)
        #expect(try await soon { try await sa.session.contact(kaID)?.isConnected == true })
        #expect(try await soon { try await texts(kaID, first).contains("eski oturumda mühürlendi") })
        try await everyoneHears("yeni oturumda", from: kaID, in: first, [kaID, sa.id])
        try await sa.dial(kbID, at: kbAddress)
        #expect(try await soon { try await sa.session.contact(kbID)?.isConnected == true })

        let trio = [sa.id, kaID, kbID]
        let second = try await sa.session.createGroup(named: "Swift kurdu", inviting: [kaID, kbID])
        try await everyoneSees(trio, in: second)
        for (index, person) in trio.enumerated() { try await everyoneHears("ikinci tur \(index)", from: person, in: second, trio) }
        try await sa.session.removeMember(kbID, fromGroup: second)
        #expect(try await soon { try await members(kbID, second).isEmpty })
        try await everyoneSees([sa.id, kaID], in: second)
        #expect(try await soon { try await epoch(kaID, second) == epoch(sa.id, second) })
        try await everyoneHears("üye çıktı", from: kaID, in: second, [sa.id, kaID])
        try await sa.session.invite([kbID], toGroup: second)
        try await everyoneSees(trio, in: second)
        try await everyoneHears("geri geldi", from: kbID, in: second, trio)
        let beforeLeave = try await epoch(sa.id, second)
        _ = try await kotlin("leave", kb, second)
        try await everyoneSees([sa.id, kaID], in: second)
        #expect(try await epoch(sa.id, second) == beforeLeave + 3)
        #expect(try await soon { try await epoch(kaID, second) == epoch(sa.id, second) })
        try await everyoneHears("son", from: sa.id, in: second, [sa.id, kaID])

        let saha = try await kotlin("createStadium", kb, "Kotlin sahası")
        _ = try await kotlin("about", kb, saha, "ilk\nikinci")
        _ = try await sb.session.joinStadium(kotlin("stadiumCode", kb, saha))
        try await sb.dial(kbID, at: kbAddress)
        #expect(try await soon { try await sb.session.stadium(saha)?.name == "Kotlin sahası" })
        #expect(try await kotlin("kind", kb, sb.id) == "1")
        _ = try await kotlin("inviteStadium", kb, saha, sa.id)
        #expect(try await soon { try await sa.session.stadium(saha) != nil })
        #expect(try await kotlin("post", kb, saha, "duyuru 🧅") == "true")
        for person in [sa, sb] {
            #expect(try await soon { try await person.session.stadiumMessages(saha).map(\.content.content) == ["duyuru 🧅"] })
            #expect(try await soon { try await person.session.stadium(saha)?.subscriberCount == 2 })
        }
        _ = try await kotlin("about", kb, saha, "yeni metin")
        #expect(try await soon { try await sb.session.stadium(saha)?.about == "yeni metin" })
        #expect(try await sb.session.snapshot().chats.map(\.id) == [kaID])
        let post = try #require(try await sb.session.stadiumMessages(saha).first).id
        _ = try await kotlin("unpost", kb, saha, post)
        #expect(try await soon { try await sb.session.stadiumMessages(saha).isEmpty })
        try await sb.session.leaveStadium(saha)
        #expect(try await soon { try await kotlin("stadium", kb, saha).contains("|1|") })
        #expect(try await soon { try await kotlin("kind", kb, sb.id) == "-1" })
        #expect(try await soon { try await sb.session.expectedPeer(kbID) == nil })
        _ = try await kotlin("endStadium", kb, saha)
        #expect(try await soon { try await sa.session.stadium(saha) == nil })
        #expect(try await sa.session.contact(kbID) != nil)

        let field = try await sc.session.createStadium(named: "Swift sahası")
        try await sc.session.setAbout("merhaba\ndünya", ofStadium: field)
        let code = try await sc.session.stadiumInvitation(field, addresses: [syntheticOnion, sc.address])
        for name in [kb, kc] {
            _ = try await kotlin("joinStadium", name, code)
            #expect(try await soon { try await kotlin("stadium", name, field).hasPrefix("Swift sahası|") })
        }
        #expect(try await sc.session.stadium(field)?.subscriberCount == 2)
        #expect(try await sc.session.snapshot().chats.isEmpty)
        try await sc.session.post("swift duyurusu", toStadium: field)
        for name in [kb, kc] {
            #expect(try await soon { try await kotlin("posts", name, field).hasSuffix("\u{1f}swift duyurusu") })
            #expect(try await soon { try await kotlin("stadium", name, field).contains("|2|") })
        }
        try await sc.session.setAbout("değişti", ofStadium: field)
        #expect(try await soon { try await kotlin("stadium", kc, field).contains("|değişti|") })
        let announced = try #require(try await sc.session.stadiumMessages(field).first).id
        try await sc.session.deleteStadiumMessage(announced, inStadium: field)
        #expect(try await soon { try await kotlin("posts", kc, field).isEmpty })
        #expect(try await kotlin("leaveStadium", kc, field) == "true")
        #expect(try await soon { try await sc.session.stadium(field)?.subscriberCount == 1 })
        #expect(try await soon { try await sc.session.expectedPeer(kcID) == nil })
        try await sc.session.deleteStadium(field)
        #expect(try await soon { try await kotlin("stadium", kb, field) == "none" })
        #expect(try await kotlin("events", kb).contains("StadiumDeleted"))

        #expect(try await kotlin("stop", "") == "stopped")
        for person in [sa, sb, sc] { await person.stop() }
    }
}

import Foundation
import StadeStorage
import Testing
@testable import StadeKit

@Suite("Message previews")
struct MessageBriefTests {
    private static func photo(bytes: Int = 64, caption: String = "") -> String {
        "STADE_IMG_V1:" + Data((0..<bytes).map { _ in UInt8.random(in: 0...255) }).base64EncodedString() + (caption.isEmpty ? "" : "\n" + caption)
    }

    private func contact(_ session: StadeSession) async throws -> String {
        let peer = try await TestDevice("Peer")
        defer { peer.remove() }
        return try await session.accept(await peer.session.invitation(), alias: "").contactID
    }

    private func save(_ id: String, _ body: String, at time: Int64, with contact: String, in session: StadeSession, vanishing: VanishMark? = nil) async throws {
        try await session.edit {
            try $0.save(ChatMessage(id: id, contactID: contact, body: body, timestamp: time, state: .received, vanishing: vanishing))
        }
    }

    private func matchesTheMessages(_ session: StadeSession) async throws -> Bool {
        let snapshot = try await session.snapshot()
        return try await session.look { storage in
            func expected(_ body: String, _ isOutgoing: Bool) -> MessagePreview {
                let content = MessageBody(body)
                return MessagePreview(
                    kind: content.kind, text: String((content.kind == .text ? content.content : content.caption).prefix(200)), isOutgoing: isOutgoing
                )
            }
            for chat in snapshot.chats {
                let last = try storage.messages(with: chat.id).last { !$0.isOutgoingControl }
                guard chat.preview == last.map({ expected($0.body, $0.isOutgoing) }), last == nil || chat.lastActivity == last?.timestamp else { return false }
            }
            for group in snapshot.groups {
                let last = try storage.groupMessages(in: group.id).filter { MessageBody($0.body).kind != .control }.max { $0.timestamp < $1.timestamp }
                guard group.preview == last.map({ expected($0.body, $0.isOutgoing) }) else { return false }
            }
            for stadium in snapshot.stadiums {
                let last = try storage.stadiumMessages(in: stadium.id).max { $0.timestamp < $1.timestamp }
                guard stadium.preview == last.map({ expected($0.body, $0.isOutgoing) }) else { return false }
            }
            return true
        }
    }

    private func database(_ device: TestDevice) throws -> SQLiteDatabase {
        try SQLiteDatabase(path: device.directory.appendingPathComponent(RecordStore.fileName).path)
    }

    private func count(_ device: TestDevice, _ sql: String) throws -> Int64 {
        let database = try database(device)
        defer { try? database.close() }
        return try database.query(sql) { $0.integer(0) }.first ?? 0
    }

    @Test func tenChatsOfPhotosAreListedWithoutReadingThePhotos() async throws {
        let device = try await TestDevice("Alice")
        defer { device.remove() }
        let session = device.session
        for chat in 0..<10 {
            let id = try await contact(session), body = Self.photo(bytes: 600_000)
            for index in 0..<20 { try await save("\(chat)-\(index)", body, at: Int64(index), with: id, in: session) }
        }
        let contacts = try await session.snapshot().chats.map(\.id)
        #expect(contacts.count == 10)
        let clock = ContinuousClock()
        let listing = try await clock.measure { for _ in 0..<5 { _ = try await session.snapshot() } } / 5
        let reading = try await clock.measure { for id in contacts { _ = try await session.look { try $0.messages(with: id).count } } }
        let searching = try await clock.measure { _ = try await session.searchEverywhere("synthetic") }
        print("MEASURE snapshot \(listing) search \(searching) reading everything \(reading)")
        #expect(listing * 10 < reading && searching * 10 < reading)
        _ = try await session.conversation(with: contacts[0])
        let again = try await clock.measure { _ = try await session.conversation(with: contacts[0]) }
        print("MEASURE open chat again \(again)")
        #expect(again * 40 < reading)
    }

    @Test func aPreviewFollowsItsMessages() async throws {
        let device = try await TestDevice("Alice")
        defer { device.remove() }
        let session = device.session, id = try await contact(session)
        let group = try await session.createGroup(named: "Synthetic"), stadium = try await session.createStadium(named: "Synthetic")
        try await save("one", "Synthetic one", at: 1, with: id, in: session)
        try await save("two", Self.photo(caption: "Synthetic caption"), at: 2, with: id, in: session)
        #expect(try await session.snapshot().chats[0].preview == MessagePreview(kind: .image, text: "Synthetic caption", isOutgoing: false))
        #expect(try await matchesTheMessages(session))
        try await session.send(String(repeating: "é", count: 900), to: id)
        #expect(try await session.snapshot().chats[0].preview?.text.count == 200)
        for index in 0..<30 { try await session.react(with: index % 2 == 0 ? "👍" : "❤️", to: "one", in: id) }
        #expect(try await matchesTheMessages(session))
        try await session.send("Synthetic group", toGroup: group)
        try await session.post("Synthetic post", toStadium: stadium)
        #expect(try await matchesTheMessages(session))
        try await session.edit { storage in
            var message = try #require(try storage.message("two", with: id))
            message.peerReaction = "👍"
            try storage.save(message)
        }
        #expect(try await matchesTheMessages(session))
        let sent = try await session.messages(with: id).last!.id
        try await session.deleteMessages([sent], in: id)
        #expect(try await session.snapshot().chats[0].preview?.kind == .image)
        #expect(try await matchesTheMessages(session))
        try await session.deleteMessages(["two", "one"], in: id)
        #expect(try await session.snapshot().chats[0].preview == nil)
        let posted = try await session.stadiumMessages(stadium)[0].id, told = try await session.groupMessages(group)[0].id
        try await session.deleteStadiumMessage(posted, inStadium: stadium)
        try await session.deleteGroupMessages([told], inGroup: group)
        let left = try await session.snapshot()
        #expect(left.groups[0].preview == nil && left.stadiums[0].preview == nil)
    }

    @Test func nothingOfAMessageStaysBehind() async throws {
        let device = try await TestDevice("Alice")
        defer { device.remove() }
        let session = device.session, id = try await contact(session), other = try await contact(session)
        let group = try await session.createGroup(named: "Synthetic"), stadium = try await session.createStadium(named: "Synthetic")
        let deadline = device.clock.now + 60_000
        try await session.edit { try $0.save(VanishSession(id: "v", contactID: id, startedAt: device.clock.now, duration: 60_000)) }
        try await save("kept", "Synthetic kept", at: 1, with: id, in: session)
        try await save("gone", "Synthetic vanishing", at: 2, with: id, in: session, vanishing: VanishMark(sessionID: "v", deadline: deadline))
        try await save("other", "Synthetic other", at: 3, with: other, in: session)
        try await session.send("Synthetic group", toGroup: group)
        try await session.post("Synthetic post", toStadium: stadium)
        #expect(try await session.searchEverywhere("synthetic").count == 5)
        #expect(try count(device, "SELECT count(*) FROM brief") == 5)
        let stored = try Data(contentsOf: device.directory.appendingPathComponent(RecordStore.fileName))
        #expect(stored.range(of: Data("Synthetic".utf8)) == nil)
        device.clock.advance(seconds: 61)
        #expect(try await session.snapshot().chats.first { $0.id == id }?.preview?.text == "Synthetic kept")
        #expect(try await session.searchEverywhere("vanishing").isEmpty)
        #expect(try count(device, "SELECT count(*) FROM brief") == 4)
        try await session.removeContact(other)
        try await session.leaveGroup(group)
        try await session.deleteStadium(stadium)
        #expect(try count(device, "SELECT count(*) FROM brief") == 1)
        #expect(try count(device, "SELECT count(*) FROM brief WHERE sequence NOT IN (SELECT sequence FROM record)") == 0)
        #expect(await session.wipe())
        #expect(!FileManager.default.fileExists(atPath: device.directory.appendingPathComponent(RecordStore.fileName).path))
    }

    @Test func anEarlierStoreGainsPreviewsAndLosesNothing() async throws {
        let device = try await TestDevice("Alice")
        defer { device.remove() }
        let session = device.session, id = try await contact(session)
        let group = try await session.createGroup(named: "Synthetic")
        for index in 0..<30 { try await save("m\(index)", index % 3 == 0 ? Self.photo() : "Synthetic \(index)", at: Int64(index), with: id, in: session) }
        try await session.send("Synthetic group", toGroup: group)
        let before = try await session.messages(with: id), snapshot = try await session.snapshot()
        await session.lock()
        let database = try database(device)
        try database.executeScript("DROP TABLE IF EXISTS brief; DROP TRIGGER IF EXISTS brief_deleted; DROP TRIGGER IF EXISTS brief_changed;")
        let sql = "SELECT payload FROM record WHERE kind IN (5, 15, 19) ORDER BY sequence"
        let rows = try database.query(sql) { $0.blob(0) }
        try database.close()
        let reopened = try device.reopened()
        #expect(try await reopened.unlock(pin: SyntheticPin.current) == .success)
        #expect(try await reopened.snapshot() == snapshot)
        #expect(try await reopened.searchEverywhere("synthetic").count == 21)
        #expect(try await reopened.messages(with: id) == before)
        #expect(try await matchesTheMessages(reopened))
        await reopened.lock()
        #expect(try count(device, "SELECT count(*) FROM brief") == 31)
        let later = try self.database(device)
        #expect(try later.query(sql) { $0.blob(0) } == rows)
        try later.close()
    }

    @Test func aForeignPreviewIsNotBelieved() async throws {
        let device = try await TestDevice("Alice")
        defer { device.remove() }
        let session = device.session, id = try await contact(session)
        try await save("one", "Synthetic one", at: 1, with: id, in: session)
        try await save("two", "Synthetic two", at: 2, with: id, in: session)
        _ = try await session.searchEverywhere("synthetic")
        await session.lock()
        let database = try database(device)
        try database.executeScript("UPDATE brief SET payload = (SELECT payload FROM brief ORDER BY sequence LIMIT 1);")
        try database.close()
        let reopened = try device.reopened()
        #expect(try await reopened.unlock(pin: SyntheticPin.current) == .success)
        #expect(try await reopened.snapshot().chats[0].preview?.text == "Synthetic two")
        await reopened.lock()
    }

    @Test func aRestoredBackupHasPreviews() async throws {
        let device = try await TestDevice("Alice"), restored = try await TestDevice()
        defer { [device, restored].forEach { $0.remove() } }
        let id = try await contact(device.session), stadium = try await device.session.createStadium(named: "Synthetic")
        try await save("one", Self.photo(caption: "Synthetic caption"), at: 1, with: id, in: device.session)
        try await device.session.post("Synthetic post", toStadium: stadium)
        let file = device.directory.appendingPathComponent("synthetic.stadeios")
        #expect(try await device.session.exportBackup(to: file, passphrase: "synthetic brief backup", pin: SyntheticPin.current) == .success)
        try await restored.session.restoreBackup(from: file, passphrase: "synthetic brief backup", pin: SyntheticPin.replacement)
        #expect(try await restored.session.snapshot().chats[0].preview?.text == "Synthetic caption")
        #expect(try await matchesTheMessages(restored.session))
        #expect(try await restored.session.searchEverywhere("post").count == 1)
    }

    @Test func aCancelledSearchStopsAndLeavesTheSessionFree() async throws {
        let device = try await TestDevice("Alice")
        defer { device.remove() }
        let session = device.session, id = try await contact(session)
        try await session.edit { storage in
            try storage.records.transaction {
                for index in 0..<3_000 {
                    try storage.save(ChatMessage(id: "m\(index)", contactID: id, body: "Synthetic \(index)", timestamp: Int64(index), state: .received))
                }
            }
        }
        #expect(try await session.searchEverywhere("synthetic").count == 50)
        let steps = SearchSteps()
        let search = Task {
            await steps.start()
            let result = await Result { try await session.searchEverywhere("synthetic") }
            await steps.finish()
            return try result.get()
        }
        while await !steps.hasStarted { await Task.yield() }
        var turns = 0
        while turns < 3, await !steps.hasFinished {
            _ = await session.isUnlocked
            turns += 1
        }
        search.cancel()
        #expect(turns == 3)
        await #expect(throws: CancellationError.self) { try await search.value }
        let locked = Task { try await session.searchEverywhere("synthetic") }
        await session.lock()
        _ = await locked.result
        #expect(await !session.isUnlocked)
    }
}

private actor SearchSteps {
    private(set) var hasStarted = false
    private(set) var hasFinished = false

    func start() { hasStarted = true }
    func finish() { hasFinished = true }
}

private extension Result where Failure == any Error {
    init(_ body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}

import Foundation
import StadeCrypto
import Testing
@testable import StadeKit

@Suite("Records and backups made before rooms")
struct EarlierRecordTests {
    private func fixture(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: "Golden", withExtension: nil)).appendingPathComponent(name)
    }

    private func useRooms(_ session: StadeSession, with peer: String) async throws {
        let group = try await session.createGroup(named: "Yeni", inviting: [peer])
        try await session.send("grup", toGroup: group)
        #expect(try await session.groupMessages(group).map(\.content.content) == ["grup"])
        let stadium = try await session.createStadium(named: "Saha")
        try await session.post("duyuru", toStadium: stadium)
        #expect(try await session.stadiumMessages(stadium).count == 1)
    }

    @Test func anEarlierDatabaseOpensAndGainsRooms() async throws {
        let device = try await TestDevice("Replaced")
        defer { device.remove() }
        await device.session.lock()
        let stored = device.directory.appendingPathComponent(RecordStore.fileName)
        try FileManager.default.removeItem(at: stored)
        try FileManager.default.copyItem(at: fixture("before-rooms.records"), to: stored)
        #expect(try await device.session.unlock(dataKey: SecretBytes(copying: Data(repeating: 9, count: 32))) == .success)
        let snapshot = try await device.session.snapshot()
        let chat = try #require(snapshot.chats.first)
        #expect(snapshot.identity?.nickname == "Ayşe" && snapshot.chats.count == 1 && chat.nickname == "Bora İş")
        let messages = try await device.session.messages(with: chat.id)
        #expect(messages.map(\.content.content) == ["eski 🧅", "eski yanıt", "bekleyen"])
        #expect(messages.first?.peerReaction == "👍")
        #expect(try await device.session.look { storage in
            let contact = try #require(try storage.contact(chat.id))
            return try contact.hasSession && storage.ratchet(for: contact) != nil
        })
        try await useRooms(device.session, with: chat.id)
    }

    @Test func anEarlierBackupRestoresAndGainsRooms() async throws {
        let device = try await TestDevice()
        defer { device.remove() }
        try await device.session.restoreBackup(from: fixture("before-rooms.stadeios"), passphrase: "synthetic earlier backup", pin: SyntheticPin.current)
        let chat = try #require(try await device.session.snapshot().chats.first)
        #expect(chat.nickname == "Bora İş")
        #expect(try await device.session.messages(with: chat.id).map(\.content.content) == ["eski 🧅", "eski yanıt", "bekleyen"])
        try await useRooms(device.session, with: chat.id)
    }
}

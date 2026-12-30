import Foundation
import StadeCrypto
import Testing
@testable import StadeKit

@Suite("Backups")
struct BackupTests {
    private static let passphrase = UUID().uuidString

    private func file() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stadeios") }

    private func pair() async throws -> (left: TestDevice, right: TestDevice, peer: String, owner: String) {
        let left = try await TestDevice("Ayşe"), right = try await TestDevice("Bora")
        let peer = try await left.session.accept(right.session.invitation(addresses: ["tor://synthetic-address.onion:5901"]), alias: "").contactID
        let owner = try await right.session.accept(left.session.invitation(), alias: "").contactID
        return (left, right, peer, owner)
    }

    private func connected(
        _ left: StadeSession, _ right: StadeSession, expecting expected: ExpectedPeer? = nil, _ body: () async throws -> Void
    ) async throws {
        let (near, far) = LoopbackConnection.pair()
        async let one: Void = left.serve(near, outbound: true, expecting: expected)
        async let two: Void = right.serve(far, outbound: false)
        try await body()
        await left.disconnect()
        await right.disconnect()
        _ = try? await (one, two)
    }

    @Test func everythingComesBackOnAnotherDeviceUnderANewPin() async throws {
        let (left, right, peer, owner) = try await pair()
        let fresh = try await TestDevice()
        let backup = file()
        defer { left.remove(); right.remove(); fresh.remove(); try? FileManager.default.removeItem(at: backup) }
        try await connected(left.session, right.session) {
            try await left.session.send("delivered before", to: peer)
            try await right.session.send("answer before", to: owner)
            #expect(try await eventually { try await left.session.messages(with: peer).count == 2 })
            #expect(try await eventually { try await left.session.messages(with: peer).contains { $0.state == .delivered } })
        }
        try await left.session.send("still waiting", to: peer)
        try await left.session.rename(peer, to: "Bora Work")
        try await left.session.setVerified(peer, true)
        try await left.session.update { $0.autoLockSeconds = 300; $0.allowsLocalConnections = true }
        try await left.session.openInvitationWindow()
        #expect(try await left.session.exportBackup(to: backup, passphrase: Self.passphrase, pin: SyntheticPin.current) == .success)
        try await fresh.session.restoreBackup(from: backup, passphrase: Self.passphrase, pin: SyntheticPin.replacement)

        #expect(try await fresh.identity == left.identity)
        let detail = try #require(try await fresh.session.contact(peer))
        #expect(detail.nickname == "Bora Work" && detail.isVerified && !detail.hasSession && detail.addressCount == 1)
        let settings = try await fresh.session.snapshot().settings
        #expect(settings.autoLockSeconds == 300 && !settings.allowsLocalConnections && settings.invitationsOpenUntil == 0)
        let restored = try await fresh.session.messages(with: peer)
        #expect(restored.map(\.content.content) == ["delivered before", "answer before", "still waiting"])
        #expect(restored.map(\.state) == [.delivered, .received, .waitingForSession])
        await fresh.session.lock()
        #expect(try await fresh.session.unlock(pin: SyntheticPin.current) == .wrong)
        #expect(try await fresh.session.unlock(pin: SyntheticPin.replacement) == .success)

        let (near, far) = LoopbackConnection.pair()
        let caller = Task { try await fresh.session.serve(near, outbound: true) }
        await #expect(throws: ProtocolFailure.notAdmitted) { try await right.session.serve(far, outbound: false) }
        await #expect(throws: (any Error).self) { try await caller.value }
        let expected = try await right.session.expectedPeer(owner)
        try await connected(right.session, fresh.session, expecting: expected) {
            #expect(try await eventually { try await right.session.messages(with: owner).count == 3 })
            try await right.session.send("after the move", to: owner)
            #expect(try await eventually { try await fresh.session.messages(with: peer).count == 4 })
            #expect(try await eventually { try await fresh.session.messages(with: peer)[2].state == .delivered })
        }
    }

    @Test func aCheckReadsTheWholeFile() async throws {
        let device = try await TestDevice("Ayşe"), backup = file()
        defer { device.remove(); try? FileManager.default.removeItem(at: backup) }
        _ = try await device.session.onionAddress()
        #expect(try await device.session.exportBackup(to: backup, passphrase: Self.passphrase, pin: SyntheticPin.current) == .success)
        let contents = try BackupFile.verify(backup, passphrase: Self.passphrase)
        #expect(contents.bytes > 0 && contents.hasOnionAddress)
        #expect(throws: BackupFailure.wrongPassphrase) { try BackupFile.verify(backup, passphrase: UUID().uuidString) }
        let bytes = try Data(contentsOf: backup)
        try bytes.dropLast().write(to: backup)
        #expect(throws: BackupFailure.self) { try BackupFile.verify(backup, passphrase: Self.passphrase) }
        #expect([500, 2048, 5 << 20, 3 << 30].map { BackupContents(bytes: $0, hasOnionAddress: true).size } == ["500 B", "2 KB", "5 MB", "3 GB"])
    }

    @Test func sessionKeysAndVanishingMessagesStayBehind() async throws {
        let (left, right, peer, _) = try await pair()
        let fresh = try await TestDevice()
        let backup = file()
        defer { left.remove(); right.remove(); fresh.remove(); try? FileManager.default.removeItem(at: backup) }
        try await left.session.send("kept", to: peer)
        try await left.session.startVanishing(in: peer, for: VanishDuration.options[0])
        try await left.session.send("gone", to: peer)
        #expect(try await left.session.exportBackup(to: backup, passphrase: Self.passphrase, pin: SyntheticPin.current) == .success)
        let reader = try BackupReader(backup, passphrase: Self.passphrase)
        var kinds = Set<RecordKind>()
        while let item = try reader.item() { kinds.insert(item.kind) }
        #expect(kinds == [.identity, .settings, .contact, .message])
        try await fresh.session.restoreBackup(from: backup, passphrase: Self.passphrase, pin: SyntheticPin.current)
        let conversation = try await fresh.session.conversation(with: peer)
        #expect(conversation.messages.map(\.body) == ["kept"])
        #expect(conversation.vanishing == nil)
    }

    @Test func theFileShowsNothingAndNeedsBothSecrets() async throws {
        let (left, right, peer, _) = try await pair()
        let backup = file()
        defer { left.remove(); right.remove(); try? FileManager.default.removeItem(at: backup) }
        try await left.session.send("Synthetic plaintext message", to: peer)
        #expect(try await left.session.exportBackup(to: backup, passphrase: Self.passphrase, pin: SyntheticPin.wrong) == .wrong)
        #expect(!FileManager.default.fileExists(atPath: backup.path))
        await #expect(throws: BackupFailure.weakPassphrase) {
            try await left.session.exportBackup(to: backup, passphrase: "1234567", pin: SyntheticPin.current)
        }
        #expect(try await left.session.exportBackup(to: backup, passphrase: Self.passphrase, pin: SyntheticPin.current) == .success)
        let contents = try Data(contentsOf: backup)
        for text in ["Synthetic plaintext", "Bora", "Ayşe", "synthetic-address", "STADE-", peer, Self.passphrase] {
            #expect(contents.range(of: Data(text.utf8)) == nil, "\(text)")
        }
        await left.session.lock()
        await #expect(throws: VaultFailure.locked) {
            try await left.session.exportBackup(to: backup, passphrase: Self.passphrase, pin: SyntheticPin.current)
        }
    }

    @Test func theDataKeyOfThisVaultExportsTheSameBackup() async throws {
        let device = try await TestDevice("Ada")
        let backup = file()
        defer { device.remove(); try? FileManager.default.removeItem(at: backup) }
        let key = try #require(try await device.session.confirm(pin: SyntheticPin.current).dataKey)
        let foreign = SecretBytes(copying: Data(repeating: 9, count: 32))
        #expect(try await device.session.exportBackup(to: backup, passphrase: Self.passphrase, dataKey: foreign) == false)
        #expect(!FileManager.default.fileExists(atPath: backup.path))
        await #expect(throws: BackupFailure.weakPassphrase) {
            try await device.session.exportBackup(to: backup, passphrase: "1234567", dataKey: key)
        }
        #expect(try await device.session.exportBackup(to: backup, passphrase: Self.passphrase, dataKey: key))
        #expect(try BackupFile.verify(backup, passphrase: Self.passphrase).hasOnionAddress == false)
        await device.session.lock()
        await #expect(throws: VaultFailure.locked) {
            try await device.session.exportBackup(to: backup, passphrase: Self.passphrase, dataKey: key)
        }
    }

    @Test func aRefusedFileLeavesNothingBehind() async throws {
        let (left, right, peer, _) = try await pair()
        let fresh = try await TestDevice()
        let backup = file()
        defer { left.remove(); right.remove(); fresh.remove(); try? FileManager.default.removeItem(at: backup) }
        let long = String(repeating: "synthetic ", count: 60_000)
        try await left.session.send(long, to: peer)
        #expect(try await left.session.exportBackup(to: backup, passphrase: Self.passphrase, pin: SyntheticPin.current) == .success)
        let good = try Data(contentsOf: backup)
        let chunk = BackupWriter.chunkLength + BackupWriter.tagLength
        #expect(good.count > BackupHeader.length + 2 * chunk)
        func flipped(_ offset: Int) -> Data {
            var copy = good
            copy[offset] ^= 1
            return copy
        }
        func swapped() -> Data {
            let start = BackupHeader.length
            return good.slice(0, start) + good.slice(start + chunk, chunk) + good.slice(start, chunk) + good.from(start + 2 * chunk)
        }
        let cases: [(Data, BackupFailure)] = [
            (Data(), .notABackup), (Data("hello world".utf8), .notABackup), (Data("STDBK1".utf8) + good.from(6), .otherPlatform),
            (Data("STDBI2".utf8) + good.from(6), .newerVersion), (good.slice(0, 20), .damaged), (good.slice(0, BackupHeader.length), .damaged),
            (flipped(6), .damaged), (flipped(20), .wrongPassphrase), (flipped(36), .wrongPassphrase), (swapped(), .wrongPassphrase),
            (flipped(BackupHeader.length + chunk + 5), .damaged), (good.slice(0, BackupHeader.length + chunk), .wrongPassphrase),
            (good.slice(0, BackupHeader.length + 2 * chunk), .damaged), (good.slice(0, good.count - 1), .damaged), (good + [0], .damaged)
        ]
        for (index, entry) in cases.enumerated() {
            try entry.0.write(to: backup)
            await #expect(throws: entry.1, "\(index)") {
                try await fresh.session.restoreBackup(from: backup, passphrase: Self.passphrase, pin: SyntheticPin.current)
            }
            #expect(await fresh.session.presence == .absent)
            #expect(await fresh.session.isUnlocked == false)
            #expect(try FileManager.default.contentsOfDirectory(atPath: fresh.directory.path).isEmpty)
        }
        try good.write(to: backup)
        await #expect(throws: BackupFailure.wrongPassphrase) {
            try await fresh.session.restoreBackup(from: backup, passphrase: Self.passphrase + "x", pin: SyntheticPin.current)
        }
        await #expect(throws: VaultFailure.alreadyInitialized) {
            try await right.session.restoreBackup(from: backup, passphrase: Self.passphrase, pin: SyntheticPin.current)
        }
        try await fresh.session.restoreBackup(from: backup, passphrase: Self.passphrase, pin: SyntheticPin.current)
        #expect(try await fresh.session.messages(with: peer).map(\.body) == [KotlinText.trimmed(long)])
    }

    @Test func aBackupThatClaimsAnotherPersonsIDIsRefused() async throws {
        let device = try await TestDevice("Ayşe"), fresh = try await TestDevice()
        let backup = file()
        defer { device.remove(); fresh.remove(); try? FileManager.default.removeItem(at: backup) }
        let owner = try LocalIdentity.generate(nickname: "a", createdAt: 0), other = try LocalIdentity.generate(nickname: "b", createdAt: 0)
        func identity(_ owner: LocalIdentity) throws -> Data {
            func copy(_ pair: CoreKeyPair) throws -> Data { try pair.privateKey.withData { $0.from(0) } }
            return try JSONEncoder().encode(IdentityRecord(
                nickname: owner.nickname, createdAt: 0, publicIdentity: owner.publicIdentity, signingPrivate: copy(owner.signing),
                handshakePrivate: copy(owner.handshake), kemPrivate: copy(owner.kem), dsaPrivate: copy(owner.dsa)
            ))
        }
        let forged = ContactRecord(id: owner.id, nickname: "b", identity: other.publicIdentity, addresses: [], createdAt: 0)
        let stray = ChatMessage(id: "1", contactID: other.id, body: "x", timestamp: 0, state: .received)
        let lists: [[BackupItem]] = [
            [], [BackupItem(kind: .contact, contents: Data())],
            [BackupItem(kind: .identity, contents: try identity(owner)), BackupItem(kind: .contact, contents: try JSONEncoder().encode(forged))],
            [BackupItem(kind: .identity, contents: try identity(owner)), BackupItem(kind: .message, contents: try JSONEncoder().encode(stray))],
            [BackupItem(kind: .identity, contents: try identity(owner)), BackupItem(kind: .session, contents: Data())]
        ]
        for items in lists {
            let writer = try BackupWriter(backup, passphrase: Self.passphrase, parameters: fastParameters)
            for item in items { try writer.append(item) }
            try writer.finish()
            await #expect(throws: BackupFailure.damaged) {
                try await fresh.session.restoreBackup(from: backup, passphrase: Self.passphrase, pin: SyntheticPin.current)
            }
            #expect(await fresh.session.presence == .absent)
        }
    }
}

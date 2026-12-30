import Foundation
import StadeCrypto
import StadeStorage
import Testing
@testable import StadeKit

@Suite("Vault and encrypted store")
struct VaultTests {
    @Test func aVaultReopensOnlyWithItsPin() async throws {
        let device = try await TestDevice("Ayşe")
        defer { device.remove() }
        let identity = try await device.identity
        #expect(StadeID.isValid(identity.stadeID))
        #expect(await device.session.presence == .present)
        await device.session.lock()
        await #expect(throws: VaultFailure.locked) { try await device.session.snapshot() }
        #expect(try await device.session.unlock(pin: SyntheticPin.wrong) == .wrong)
        #expect(try await device.session.unlock(pin: SyntheticPin.current) == .success)
        #expect(try await device.identity == identity)
        let reopened = try device.reopened()
        #expect(try await reopened.unlock(pin: SyntheticPin.current) == .success)
        #expect(try await reopened.snapshot().identity == identity)
    }

    @Test func shortAndNonNumericPinsAreRefused() async throws {
        let device = try await TestDevice()
        defer { device.remove() }
        for pin in [SyntheticPin.random(5), SyntheticPin.random(17), SyntheticPin.random(5) + "a", "١٢٣٤٥٦"] {
            await #expect(throws: VaultFailure.invalidPin) { try await device.session.create(pin: pin, nickname: "a") }
        }
        #expect(await device.session.presence == .absent)
        await #expect(throws: (any Error).self) { try await device.session.create(pin: SyntheticPin.current, nickname: " \u{200b} ") }
        #expect(await device.session.presence == .absent)
    }

    @Test func wrongPinsWaitLongerAndSurviveARestart() async throws {
        let device = try await TestDevice("a")
        defer { device.remove() }
        await device.session.lock()
        #expect(try await device.session.unlock(pin: SyntheticPin.wrong) == .wrong)
        #expect(try await device.session.unlock(pin: SyntheticPin.wrong) == .wrong)
        for seconds: Int64 in [5, 15, 30, 60, 300, 900, 3600, 86400, 86400] {
            let until = device.clock.now + seconds * 1000
            #expect(try await device.session.unlock(pin: SyntheticPin.wrong) == .lockedOut(untilMillis: until))
            let restarted = try device.reopened()
            #expect(try await restarted.unlock(pin: SyntheticPin.current) == .lockedOut(untilMillis: until))
            device.clock.advance(seconds: seconds)
        }
        #expect(try await device.session.unlock(pin: SyntheticPin.current) == .success)
        await device.session.lock()
        #expect(try await device.session.unlock(pin: SyntheticPin.wrong) == .wrong)
    }

    @Test func changingThePinKeepsTheData() async throws {
        let device = try await TestDevice("a")
        defer { device.remove() }
        let identity = try await device.identity
        #expect(try await device.session.changePin(current: SyntheticPin.wrong, new: SyntheticPin.replacement) == .wrong)
        #expect(try await device.session.changePin(current: SyntheticPin.current, new: SyntheticPin.replacement) == .success)
        await device.session.lock()
        #expect(try await device.session.unlock(pin: SyntheticPin.current) == .wrong)
        #expect(try await device.session.unlock(pin: SyntheticPin.replacement) == .success)
        #expect(try await device.identity == identity)
    }

    @Test func aReleasedDataKeyOpensTheStoreAndAStaleOneDoesNot() async throws {
        let device = try await TestDevice("a")
        defer { device.remove() }
        #expect(try await device.session.confirm(pin: SyntheticPin.wrong).dataKey == nil)
        let key = try #require(try await device.session.confirm(pin: SyntheticPin.current).dataKey)
        await device.session.lock()
        #expect(try await device.session.unlock(dataKey: SecretBytes(copying: Data(count: 32))) == .wrong)
        #expect(await device.session.isUnlocked == false)
        #expect(try await device.session.unlock(dataKey: key) == .success)
    }

    @Test func missingPiecesAreReportedAndNeverReplaced() async throws {
        let device = try await TestDevice("a")
        defer { device.remove() }
        await device.session.lock()
        let secret = try #require(try device.secret.read())
        try device.secret.delete()
        #expect(await device.session.presence == .unreadable)
        await #expect(throws: VaultFailure.unreadable) { try await device.session.unlock(pin: SyntheticPin.current) }
        await #expect(throws: VaultFailure.alreadyInitialized) { try await device.session.create(pin: SyntheticPin.current, nickname: "b") }
        try device.secret.write(secret)
        #expect(await device.session.presence == .present)
        let store = device.directory.appendingPathComponent(RecordStore.fileName)
        let contents = try Data(contentsOf: store)
        try FileManager.default.removeItem(at: store)
        #expect(await device.session.presence == .unreadable)
        await #expect(throws: StoreFailure.damaged) { try await device.session.unlock(pin: SyntheticPin.current) }
        #expect(!FileManager.default.fileExists(atPath: store.path))
        try contents.write(to: store)
        #expect(try await device.session.unlock(pin: SyntheticPin.current) == .success)
    }

    @Test func nothingReadableReachesTheDisk() async throws {
        let device = try await TestDevice("Synthetic Owner Name")
        let peer = try await TestDevice("Synthetic Peer Name")
        defer { device.remove(); peer.remove() }
        let contact = try await device.session.accept(peer.session.invitation(addresses: ["tor://synthetic-address.onion:5901"]), alias: "")
        try await device.session.send("Synthetic plaintext message", to: contact.contactID)
        let owner = try await device.identity
        await device.session.lock()
        let files = try FileManager.default.contentsOfDirectory(at: device.directory, includingPropertiesForKeys: nil)
        #expect(Set(files.map(\.lastPathComponent)) == [PinVault.fileName, RecordStore.fileName])
        for file in files {
            let contents = try Data(contentsOf: file)
            for text in ["Synthetic", "synthetic-address", "STADE-", owner.stadeID, contact.contactID] {
                #expect(contents.range(of: Data(text.utf8)) == nil, "\(text) in \(file.lastPathComponent)")
            }
            let holdsPin = contents.range(of: Data(SyntheticPin.current.utf8)) != nil
            #expect(!holdsPin)
        }
    }

    @Test func recordsCannotBeMovedOrChanged() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("records")
        let key = SecretBytes(copying: Data(repeating: 7, count: 32))
        let store = try RecordStore(file: file, dataKey: key, creating: true)
        try store.put(.contact, id: "one", Data("1".utf8))
        try store.put(.contact, id: "two", Data("2".utf8))
        #expect(try store.list(.contact) == [Data("1".utf8), Data("2".utf8)])
        try store.put(.contact, id: "one", Data("1b".utf8))
        #expect(try store.list(.contact) == [Data("1b".utf8), Data("2".utf8)])
        #expect(try store.list(.contact, newest: 1) == [Data("2".utf8)])
        let raw = try SQLiteDatabase(path: file.path)
        try raw.execute("UPDATE record SET payload = (SELECT payload FROM record WHERE kind = 3 ORDER BY sequence DESC LIMIT 1) WHERE sequence = (SELECT MIN(sequence) FROM record WHERE kind = 3)")
        #expect(throws: StoreFailure.damaged) { try store.get(.contact, id: "one") }
        #expect(try store.get(.contact, id: "two") == Data("2".utf8))
        #expect(throws: StoreFailure.wrongKey) { try RecordStore(file: file, dataKey: SecretBytes(copying: Data(count: 32)), creating: false) }
    }

    @Test func theDuressPinIsRecognisedOnlyOnTheLockScreen() async throws {
        let device = try await TestDevice("a")
        defer { device.remove() }
        let identity = try await device.identity
        #expect(try await device.session.snapshot().hasDuressPin == false)
        #expect(try await device.session.setDuressPin(SyntheticPin.duress, current: SyntheticPin.wrong) == .wrong)
        #expect(try await device.session.snapshot().hasDuressPin == false)
        await #expect(throws: VaultFailure.pinsMustDiffer) {
            try await device.session.setDuressPin(SyntheticPin.current, current: SyntheticPin.current)
        }
        await #expect(throws: VaultFailure.invalidPin) {
            try await device.session.setDuressPin(SyntheticPin.random(5), current: SyntheticPin.current)
        }
        #expect(try await device.session.setDuressPin(SyntheticPin.duress, current: SyntheticPin.current) == .success)
        #expect(try await device.session.snapshot().hasDuressPin)
        #expect(try await device.session.confirm(pin: SyntheticPin.duress).outcome == .wrong)
        #expect(try await device.session.confirm(pin: SyntheticPin.current).outcome == .success)
        await device.session.lock()
        let restarted = try device.reopened()
        #expect(try await restarted.unlock(pin: SyntheticPin.wrong) == .wrong)
        #expect(try await restarted.unlock(pin: SyntheticPin.duress) == .duress)
        #expect(await restarted.isUnlocked == false)
        #expect(await restarted.presence == .present)
        #expect(try await restarted.unlock(pin: SyntheticPin.current) == .success)
        #expect(try await restarted.snapshot().identity == identity)
        try await restarted.clearDuressPin()
        #expect(try await restarted.snapshot().hasDuressPin == false)
        await restarted.lock()
        await #expect(throws: VaultFailure.locked) { try await restarted.clearDuressPin() }
        #expect(try await restarted.unlock(pin: SyntheticPin.duress) == .wrong)
    }

    @Test func theDuressPinWorksDuringAWaitAndSurvivesAPinChange() async throws {
        let device = try await TestDevice("a")
        defer { device.remove() }
        #expect(try await device.session.setDuressPin(SyntheticPin.duress, current: SyntheticPin.current) == .success)
        await #expect(throws: VaultFailure.pinsMustDiffer) {
            try await device.session.changePin(current: SyntheticPin.current, new: SyntheticPin.duress)
        }
        #expect(try await device.session.changePin(current: SyntheticPin.current, new: SyntheticPin.replacement) == .success)
        await device.session.lock()
        for _ in 0..<2 { #expect(try await device.session.unlock(pin: SyntheticPin.wrong) == .wrong) }
        let until = device.clock.now + 5000
        #expect(try await device.session.unlock(pin: SyntheticPin.wrong) == .lockedOut(untilMillis: until))
        #expect(try await device.session.unlock(pin: SyntheticPin.replacement) == .lockedOut(untilMillis: until))
        #expect(try await device.session.unlock(pin: SyntheticPin.duress) == .duress)
        #expect(await device.session.lockedUntil == until)
    }

    @Test func aWrongPinTakesTheSameWorkWithAndWithoutADuressPin() async throws {
        func work(duress: Bool) async throws -> [Int] {
            let device = try await TestDevice("a")
            defer { device.remove() }
            if duress { #expect(try await device.session.setDuressPin(SyntheticPin.duress, current: SyntheticPin.current) == .success) }
            await device.session.lock()
            var steps = [Int]()
            for _ in 0..<4 {
                let before = device.secret.reads
                _ = try await device.session.unlock(pin: SyntheticPin.wrong)
                steps.append(device.secret.reads - before)
            }
            return steps
        }
        let plain = try await work(duress: false)
        #expect(try await work(duress: true) == plain && !plain.contains(0))
    }

    @Test func aDataKeyIsConfirmedOnlyForThisVault() async throws {
        let device = try await TestDevice("a")
        defer { device.remove() }
        let own = try #require(try await device.session.confirm(pin: SyntheticPin.current).dataKey)
        #expect(try await device.session.confirm(dataKey: own))
        #expect(try await device.session.confirm(dataKey: SecretBytes(copying: Data(repeating: 9, count: 32))) == false)
        #expect(try await device.session.snapshot().identity?.nickname == "a")
        await device.session.lock()
        await #expect(throws: VaultFailure.locked) { try await device.session.confirm(dataKey: own) }
    }

    @Test func aDuressWipeLeavesNoTrace() async throws {
        let device = try await TestDevice("a")
        defer { device.remove() }
        #expect(try await device.session.setDuressPin(SyntheticPin.duress, current: SyntheticPin.current) == .success)
        await device.session.lock()
        #expect(try await device.session.unlock(pin: SyntheticPin.duress) == .duress)
        #expect(await device.session.wipe())
        #expect(await device.session.presence == .absent)
        #expect(try device.secret.read() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: device.directory.path).isEmpty)
        try await device.session.create(pin: SyntheticPin.duress, nickname: "b")
        #expect(try await device.session.snapshot().hasDuressPin == false)
    }

    @Test func wipingRemovesEverything() async throws {
        let device = try await TestDevice("a")
        defer { device.remove() }
        #expect(await device.session.wipe())
        #expect(await device.session.presence == .absent)
        #expect(try device.secret.read() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: device.directory.path).isEmpty)
        try await device.session.create(pin: SyntheticPin.current, nickname: "b")
        #expect(try await device.identity.nickname == "b")
    }
}

@Suite("Contacts and conversations")
struct ConversationTests {
    @Test func anInvitationBecomesAContactThatIsNotConnected() async throws {
        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob")
        defer { alice.remove(); bob.remove() }
        let code = try await bob.session.invitation(addresses: ["tor://bob.onion:5901"])
        let accepted = try await alice.session.accept(code, alias: "")
        #expect(accepted.isNew)
        #expect(try await accepted.contactID == bob.identity.stadeID)
        let detail = try #require(try await alice.session.contact(accepted.contactID))
        #expect(detail.nickname == "Bob" && !detail.hasSession && !detail.isVerified && detail.addressCount == 1)
        #expect(try await alice.session.accept(code, alias: "Bobby") == Acceptance(contactID: accepted.contactID, isNew: false))
        #expect(try await alice.session.snapshot().chats.map(\.nickname) == ["Bobby"])
        await #expect(throws: AcceptFailure.ownInvitation) { try await bob.session.accept(code, alias: "") }
        await #expect(throws: AcceptFailure.invalid(.missingPrefix("HELLO"))) { try await alice.session.accept("hello", alias: "") }
    }

    @Test func messagesWithoutASessionStayWaiting() async throws {
        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob")
        defer { alice.remove(); bob.remove() }
        let id = try await alice.session.accept(bob.session.invitation(), alias: "").contactID
        try await alice.session.send("  merhaba \n", to: id)
        let messages = try await alice.session.messages(with: id)
        #expect(messages.map(\.body) == ["merhaba"])
        #expect(messages.map(\.state) == [.waitingForSession])
        await #expect(throws: MessageFailure.empty) { try await alice.session.send(" ", to: id) }
        try await alice.session.send("STADE_IMG_V1:AAAA", to: id)
        #expect(try await alice.session.messages(with: id).last?.content.kind == .text)
        await #expect(throws: MessageFailure.unknownContact) { try await alice.session.send("a", to: "STADE-0000-0000-0000") }
    }

    @Test func deletingAContactRemovesItsMessages() async throws {
        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob")
        defer { alice.remove(); bob.remove() }
        let code = try await bob.session.invitation()
        let id = try await alice.session.accept(code, alias: "").contactID
        try await alice.session.send("a", to: id)
        try await alice.session.setVerified(id, true)
        try await alice.session.removeContact(id)
        #expect(try await alice.session.snapshot().chats.isEmpty)
        _ = try await alice.session.accept(code, alias: "")
        #expect(try await alice.session.messages(with: id).isEmpty)
        #expect(try await alice.session.contact(id)?.isVerified == false)
    }

    private func connect(
        _ dialer: StadeSession, _ listener: StadeSession, expecting expected: ExpectedPeer? = nil,
        bindings: (Data?, Data?) = (nil, nil)
    ) -> (dialer: Task<Void, any Error>, listener: Task<Void, any Error>, wires: (LoopbackConnection, LoopbackConnection)) {
        let wires = LoopbackConnection.pair(bindings: bindings)
        return (
            Task { try await dialer.serve(wires.0, outbound: true, expecting: expected, stepLimit: .seconds(10)) },
            Task { try await listener.serve(wires.1, outbound: false, stepLimit: .seconds(10)) },
            wires
        )
    }

    @Test func waitingMessagesAreSealedAndDeliveredOverALoopback() async throws {
        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob")
        defer { alice.remove(); bob.remove() }
        let bobID = try await alice.session.accept(bob.session.invitation(), alias: "").contactID
        let aliceID = try await alice.identity.stadeID
        try await alice.session.send("one", to: bobID)
        try await alice.session.send("two", to: bobID)
        try await bob.session.openInvitationWindow()
        let link = connect(alice.session, bob.session, expecting: try await alice.session.expectedPeer(bobID))
        #expect(try await eventually { try await alice.session.messages(with: bobID).allSatisfy { $0.state == .delivered } })
        #expect(try await bob.session.messages(with: aliceID).map(\.body) == ["one", "two"])
        #expect(try await bob.session.snapshot().unread == 2)
        try await bob.session.send("üç", to: aliceID)
        #expect(try await eventually { try await alice.session.messages(with: bobID).last?.body == "üç" })
        #expect(link.wires.0.sent.contains { $0.type == .binaryMessage })
        #expect(!link.wires.0.sent.contains { $0.payload.range(of: Data("one".utf8)) != nil })
        await link.wires.0.close()
        _ = await (link.dialer.result, link.listener.result)

        try await alice.session.send("offline", to: bobID)
        #expect(try await alice.session.messages(with: bobID).last?.state == .sealed)
        await alice.session.lock()
        #expect(try await alice.session.unlock(pin: SyntheticPin.current) == .success)
        bob.clock.advance(seconds: 2 * 24 * 3600)
        let again = connect(bob.session, alice.session)
        #expect(try await eventually { try await alice.session.messages(with: bobID).allSatisfy { $0.state == .delivered || $0.state == .received } })
        #expect(!again.wires.0.sent.contains { $0.type == .kemOffer } && !again.wires.1.sent.contains { $0.type == .kemOffer })
        #expect(try await bob.session.messages(with: aliceID).map(\.body) == ["one", "two", "üç", "offline"])
        #expect(try await alice.session.contact(bobID)?.safetyNumber == bob.session.contact(aliceID)?.safetyNumber)
        await alice.session.lock()
        await bob.session.lock()
        _ = await (again.dialer.result, again.listener.result)
    }

    @Test func aStrangerGetsNoGreetingWhenNoInvitationIsOpen() async throws {
        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob")
        defer { alice.remove(); bob.remove() }
        let link = connect(alice.session, bob.session)
        await #expect(throws: ProtocolFailure.notAdmitted) { try await link.listener.value }
        await #expect(throws: (any Error).self) { try await link.dialer.value }
        #expect(link.wires.1.sent.isEmpty)
        #expect(try await bob.session.snapshot().chats.isEmpty)
    }

    @Test func theInvitedIdentityMustAnswer() async throws {
        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob"), mallory = try await TestDevice("Mallory")
        defer { alice.remove(); bob.remove(); mallory.remove() }
        let bobID = try await alice.session.accept(bob.session.invitation(), alias: "").contactID
        try await mallory.session.openInvitationWindow()
        let link = connect(alice.session, mallory.session, expecting: try await alice.session.expectedPeer(bobID))
        await #expect(throws: ProtocolFailure.identityMismatch) { try await link.dialer.value }
        _ = await link.listener.result
        #expect(try await alice.session.contact(bobID)?.hasSession == false)
    }

    @Test func aDifferentLinkBindingIsRejected() async throws {
        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob")
        defer { alice.remove(); bob.remove() }
        let bobID = try await alice.session.accept(bob.session.invitation(), alias: "").contactID
        try await bob.session.openInvitationWindow()
        let link = connect(
            alice.session, bob.session, expecting: try await alice.session.expectedPeer(bobID),
            bindings: (Data(repeating: 1, count: 32), Data(repeating: 2, count: 32))
        )
        await #expect(throws: ProtocolFailure.signatureRejected) { try await link.dialer.value }
        _ = await link.listener.result
        #expect(try await alice.session.contact(bobID)?.hasSession == false)
    }

    @Test func aRepeatedOrForgedMessageIsNotStoredTwice() async throws {
        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob")
        defer { alice.remove(); bob.remove() }
        let bobID = try await alice.session.accept(bob.session.invitation(), alias: "").contactID
        let aliceID = try await alice.identity.stadeID
        try await bob.session.openInvitationWindow()
        let link = connect(alice.session, bob.session, expecting: try await alice.session.expectedPeer(bobID))
        #expect(try await eventually { try await alice.session.contact(bobID)?.hasSession == true })
        try await alice.session.send("once", to: bobID)
        #expect(try await eventually { try await alice.session.messages(with: bobID).last?.state == .delivered })
        let frame = try #require(link.wires.0.sent.last { $0.type == .binaryMessage })
        let acknowledged = link.wires.1.sent.count
        try await link.wires.0.send(frame.encoded())
        let answered = await eventually { link.wires.1.sent.count == acknowledged + 1 }
        #expect(answered)
        let envelope = try #require(MessageEnvelope(record: frame))
        let forged = MessageEnvelope(messageID: "forged", timestamp: envelope.timestamp, ratchetFrame: envelope.ratchetFrame)
        try await link.wires.0.send(forged.record(wireProtocol: 2).encoded())
        try await alice.session.send("after", to: bobID)
        #expect(try await eventually { try await alice.session.messages(with: bobID).last?.state == .delivered })
        #expect(try await bob.session.messages(with: aliceID).map(\.body) == ["once", "after"])
        await link.wires.0.close()
        _ = await (link.dialer.result, link.listener.result)
    }

    @Test func aSilentPeerTimesOut() async throws {
        let alice = try await TestDevice("Alice")
        defer { alice.remove() }
        let wires = LoopbackConnection.pair()
        await #expect(throws: ProtocolFailure.timedOut) {
            try await alice.session.serve(wires.0, outbound: true, stepLimit: .milliseconds(50))
        }
    }

    @Test func localAddressesOnlyReachLocalPeers() {
        let own = ["tor://a.onion:5901", "lan://192.0.2.1:5901", " "]
        #expect(AddressSharing.shareable(own, with: "tor://b.onion:5901") == ["tor://a.onion:5901"])
        #expect(AddressSharing.shareable(own, with: "lan://192.0.2.2:5901") == ["tor://a.onion:5901", "lan://192.0.2.1:5901"])
        #expect(AddressSharing.merged(["tor://x", "lan://old"], fresh: ["lan://new", "tor://x"]) == ["tor://x", "lan://new"])
    }
}

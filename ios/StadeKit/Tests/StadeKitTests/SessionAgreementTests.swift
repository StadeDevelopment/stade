import Foundation
import Testing
@testable import StadeKit

private struct InterruptedSend: Error {}

private struct InterceptedConnection: PeerConnection {
    let wire: LoopbackConnection
    var beforeSend: @Sendable (RecordType) async throws -> Void = { _ in }
    var afterSend: @Sendable (RecordType) async throws -> Void = { _ in }
    var beforeClose: @Sendable () async -> Void = {}

    var remoteAddress: String { wire.remoteAddress }
    var linkBinding: Data? { wire.linkBinding }

    func send(_ frame: Data) async throws {
        let type = try #require(WireRecord(frame: frame)).type
        try await beforeSend(type)
        try await wire.send(frame)
        try await afterSend(type)
    }

    func receive() async throws -> Data? { try await wire.receive() }

    func close() async {
        await beforeClose()
        await wire.close()
    }
}

private struct SelectiveConnection: PeerConnection {
    let wire: LoopbackConnection
    var passes: @Sendable (RecordType) -> Bool = { _ in true }
    var beforeSending: @Sendable (RecordType) async -> Void = { _ in }
    var beforeReceiving: @Sendable (RecordType) async -> Void = { _ in }

    var remoteAddress: String { wire.remoteAddress }
    var linkBinding: Data? { wire.linkBinding }

    func send(_ frame: Data) async throws {
        let type = try #require(WireRecord(frame: frame)).type
        await beforeSending(type)
        if passes(type) { try await wire.send(frame) }
    }

    func receive() async throws -> Data? {
        guard let frame = try await wire.receive() else { return nil }
        await beforeReceiving(try #require(WireRecord(frame: frame)).type)
        return frame
    }

    func close() async { await wire.close() }
}

private final class Gate: Sendable {
    private let stream: AsyncStream<Void>
    private let feed: AsyncStream<Void>.Continuation

    init() { (stream, feed) = AsyncStream.makeStream() }
    func open() { feed.finish() }
    func pass() async { for await _ in stream {} }
}

private let handshakeRecords: Set<RecordType> = [.hello, .auth, .kemOffer]

private extension StadeSession {
    func sessionContents(with contactID: String) throws -> Data? { try stored().records.get(.session, id: contactID) }
}

@Suite("Both sides agree on the session")
struct SessionAgreementTests {
    private struct Restored {
        let old: TestDevice
        let peer: TestDevice
        let fresh: TestDevice
        let ownerID: String
        let peerID: String

        func remove() { for device in [old, peer, fresh] { device.remove() } }
    }

    private func people(firstOffers: Bool) async throws -> (first: TestDevice, second: TestDevice) {
        let one = try await TestDevice("Ayşe"), two = try await TestDevice("Bora")
        let inOrder = RootKey.isAlice(try await one.identity.stadeID, try await two.identity.stadeID) == firstOffers
        return inOrder ? (one, two) : (two, one)
    }

    private func restored(offeringKey restoredOffers: Bool) async throws -> Restored {
        let (old, peer) = try await people(firstOffers: restoredOffers)
        let fresh = try await TestDevice()
        let peerID = try await old.session.accept(peer.session.invitation(), alias: "").contactID
        let ownerID = try await peer.session.accept(old.session.invitation(), alias: "").contactID
        let (near, far) = LoopbackConnection.pair()
        async let one: Void = old.session.serve(near, outbound: true)
        async let two: Void = peer.session.serve(far, outbound: false)
        try await old.session.send("before", to: peerID)
        #expect(try await eventually { try await old.session.messages(with: peerID).last?.state == .delivered })
        await old.session.disconnect()
        await peer.session.disconnect()
        _ = try? await (one, two)
        let backup = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stadeios")
        defer { try? FileManager.default.removeItem(at: backup) }
        let passphrase = UUID().uuidString
        #expect(try await old.session.exportBackup(to: backup, passphrase: passphrase, pin: SyntheticPin.current) == .success)
        try await fresh.session.restoreBackup(from: backup, passphrase: passphrase, pin: SyntheticPin.current)
        return Restored(old: old, peer: peer, fresh: fresh, ownerID: ownerID, peerID: peerID)
    }

    private func expectBothDirections(_ people: Restored) async throws {
        let (near, far) = LoopbackConnection.pair()
        let expected = try await people.peer.session.expectedPeer(people.ownerID)
        let dialer = Task { try await people.peer.session.serve(near, outbound: true, expecting: expected) }
        let listener = Task { try await people.fresh.session.serve(far, outbound: false) }
        try await people.fresh.session.send("from the restored device", to: people.peerID)
        try await people.peer.session.send("to the restored device", to: people.ownerID)
        #expect(try await eventually { try await people.peer.session.messages(with: people.ownerID).contains { $0.body == "from the restored device" } })
        #expect(try await eventually { try await people.fresh.session.messages(with: people.peerID).contains { $0.body == "to the restored device" } })
        for (session, contact) in [(people.fresh.session, people.peerID), (people.peer.session, people.ownerID)] {
            #expect(try await eventually { try await session.messages(with: contact).allSatisfy { $0.state == .delivered || $0.state == .received } })
        }
        await people.fresh.session.disconnect()
        await people.peer.session.disconnect()
        _ = await (dialer.result, listener.result)
    }

    @Test func aRefusedKeyOfferNeverBecomesASession() async throws {
        let people = try await restored(offeringKey: true)
        defer { people.remove() }
        let (near, far) = LoopbackConnection.pair()
        let refusing = InterceptedConnection(wire: far, beforeClose: {
            _ = await eventually { near.sent.contains { $0.type == .kemOffer } }
        })
        let (connected, feed) = AsyncStream.makeStream(of: Void.self)
        let caller = Task { try await people.fresh.session.serve(near, outbound: true) { feed.yield() } }
        await #expect(throws: ProtocolFailure.notAdmitted) { try await people.peer.session.serve(refusing, outbound: false) }
        await #expect(throws: ProtocolFailure.closed) { try await caller.value }
        feed.finish()
        #expect(await !connected.contains { _ in true })
        #expect(near.sent.contains { $0.type == .kemOffer })
        #expect(try await people.fresh.session.contact(people.peerID)?.hasSession == false)
        try await expectBothDirections(people)
    }

    @Test func anOfferWhoseSenderStopsNeverBecomesASession() async throws {
        let people = try await restored(offeringKey: false)
        defer { people.remove() }
        let (near, far) = LoopbackConnection.pair()
        let interrupted = InterceptedConnection(wire: near, afterSend: { if $0 == .kemOffer { throw InterruptedSend() } })
        let expected = try await people.peer.session.expectedPeer(people.ownerID)
        let listener = Task { try await people.fresh.session.serve(far, outbound: false) }
        await #expect(throws: InterruptedSend.self) {
            try await people.peer.session.serve(interrupted, outbound: true, expecting: expected)
        }
        _ = await listener.result
        #expect(try await people.fresh.session.contact(people.peerID)?.hasSession == false)
        try await expectBothDirections(people)
    }

    @Test(arguments: [true, false])
    func anAcceptedSessionIsKeptWithoutAnyMessage(restoredOffers: Bool) async throws {
        let people = try await restored(offeringKey: restoredOffers)
        defer { people.remove() }
        let expected = try await people.peer.session.expectedPeer(people.ownerID)
        let first = LoopbackConnection.pair()
        let dialer = Task { try await people.peer.session.serve(first.0, outbound: true, expecting: expected) }
        let (connected, feed) = AsyncStream.makeStream(of: Void.self)
        let listener = Task { try await people.fresh.session.serve(first.1, outbound: false) { feed.yield() } }
        #expect(try await eventually { try await people.fresh.session.contact(people.peerID)?.hasSession == true })
        #expect(try await people.fresh.session.contact(people.peerID)?.isConnected == true)
        feed.finish()
        #expect(await connected.reduce(into: 0) { count, _ in count += 1 } == 1)
        await people.fresh.session.disconnect()
        await people.peer.session.disconnect()
        _ = await (dialer.result, listener.result)

        let second = LoopbackConnection.pair()
        let caller = Task { try await people.fresh.session.serve(second.0, outbound: true) }
        let answerer = Task { try await people.peer.session.serve(second.1, outbound: false) }
        try await people.fresh.session.send("after a pause", to: people.peerID)
        #expect(try await eventually { try await people.fresh.session.messages(with: people.peerID).last?.state == .delivered })
        #expect(!(second.0.sent + second.1.sent).contains { $0.type == .kemOffer })
        await people.fresh.session.disconnect()
        await people.peer.session.disconnect()
        _ = await (caller.result, answerer.result)
    }

    @Test func aRefusedDuplicateLeavesTheLiveSessionAlone() async throws {
        let (alice, bob) = try await people(firstOffers: true)
        defer { alice.remove(); bob.remove() }
        let bobID = try await alice.session.accept(bob.session.invitation(), alias: "").contactID
        let aliceID = try await bob.session.accept(alice.session.invitation(), alias: "").contactID
        let (reached, atOffer) = AsyncStream.makeStream(of: Void.self)
        let (resumed, resume) = AsyncStream.makeStream(of: Void.self)
        try await alice.session.openInvitationWindow()
        let slow = LoopbackConnection.pair()
        let held = InterceptedConnection(wire: slow.1, beforeSend: {
            guard $0 == .auth else { return }
            atOffer.finish()
            for await _ in resumed {}
        })
        let slowDialer = Task { try await bob.session.serve(slow.0, outbound: true) }
        let slowListener = Task { try await alice.session.serve(held, outbound: false) }
        for await _ in reached {}

        let quick = LoopbackConnection.pair()
        let quickDialer = Task { try await alice.session.serve(quick.0, outbound: true) }
        let quickListener = Task { try await bob.session.serve(quick.1, outbound: false) }
        #expect(try await eventually {
            let one = try await alice.session.contact(bobID)?.isConnected, two = try await bob.session.contact(aliceID)?.isConnected
            return one == true && two == true
        })
        let before = (try await alice.session.sessionContents(with: bobID), try await bob.session.sessionContents(with: aliceID))
        #expect(before.0 != nil && before.1 != nil)
        resume.finish()
        await #expect(throws: ProtocolFailure.sessionUnavailable) { try await slowListener.value }
        await #expect(throws: (any Error).self) { try await slowDialer.value }
        #expect(try await alice.session.sessionContents(with: bobID) == before.0)
        #expect(try await bob.session.sessionContents(with: aliceID) == before.1)
        try await alice.session.send("still here", to: bobID)
        #expect(try await eventually { try await alice.session.messages(with: bobID).last?.state == .delivered })
        await alice.session.disconnect()
        await bob.session.disconnect()
        _ = await (quickDialer.result, quickListener.result)
    }

    private func expectAgreement(_ one: StadeSession, _ two: StadeSession, ids: (one: String, two: String), _ label: String) async throws {
        try await one.send(label + " out", to: ids.two)
        try await two.send(label + " back", to: ids.one)
        #expect(try await eventually { try await two.messages(with: ids.one).contains { $0.body == label + " out" } }, "\(label) out")
        #expect(try await eventually { try await one.messages(with: ids.two).contains { $0.body == label + " back" } }, "\(label) back")
    }

    private func isLinked(_ people: Restored) async throws -> Bool {
        let one = try await people.fresh.session.contact(people.peerID)?.isConnected
        let two = try await people.peer.session.contact(people.ownerID)?.isConnected
        return one == true && two == true
    }

    private func acceptWithoutAnswering(_ people: Restored, during body: () async throws -> Void = {}) async throws {
        let before = try await people.peer.session.sessionContents(with: people.ownerID)
        let (near, far) = LoopbackConnection.pair()
        let unheard = SelectiveConnection(wire: far, passes: { handshakeRecords.contains($0) })
        let dialer = Task { try await people.fresh.session.serve(near, outbound: true) }
        let listener = Task { try await people.peer.session.serve(unheard, outbound: false) }
        #expect(try await eventually { try await people.peer.session.sessionContents(with: people.ownerID) != before })
        try await body()
        await near.close()
        await far.close()
        _ = await (dialer.result, listener.result)
        #expect(try await people.fresh.session.contact(people.peerID)?.hasSession == false)
    }

    @Test(arguments: [true, false])
    func aSecondHandshakeKeepsKeysThePeerHasNotProvenYet(restoredOffers: Bool) async throws {
        let people = try await restored(offeringKey: restoredOffers)
        defer { people.remove() }
        let unaware = try await TestDevice()
        defer { unaware.remove() }
        let backup = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stadeios")
        defer { try? FileManager.default.removeItem(at: backup) }
        let passphrase = UUID().uuidString
        _ = try await people.fresh.session.exportBackup(to: backup, passphrase: passphrase, pin: SyntheticPin.current)
        try await unaware.session.restoreBackup(from: backup, passphrase: passphrase, pin: SyntheticPin.current)
        try await people.peer.session.openInvitationWindow()
        let before = try await people.peer.session.sessionContents(with: people.ownerID)

        let peerDials = people.peerID < people.ownerID
        let transit = Gate()
        let first = LoopbackConnection.pair()
        let hold: @Sendable (RecordType) async -> Void = { if !handshakeRecords.contains($0) { await transit.pass() } }
        let slow = SelectiveConnection(wire: first.0, beforeSending: hold, beforeReceiving: hold)
        let slowOwner = Task { try await people.fresh.session.serve(slow, outbound: !peerDials) }
        let slowPeer = Task { try await people.peer.session.serve(first.1, outbound: peerDials) }
        #expect(try await eventually { try await people.peer.session.sessionContents(with: people.ownerID) != before })
        let agreed = try await people.peer.session.sessionContents(with: people.ownerID)

        let second = LoopbackConnection.pair()
        let limit = Task {
            try await Task.sleep(for: .seconds(5))
            await second.0.close()
            await second.1.close()
        }
        let secondOwner = Task { try await unaware.session.serve(second.0, outbound: !peerDials) }
        await #expect(throws: ProtocolFailure.sessionUnavailable) { try await people.peer.session.serve(second.1, outbound: peerDials) }
        await #expect(throws: (any Error).self) { try await secondOwner.value }
        limit.cancel()
        #expect(try await unaware.session.contact(people.peerID)?.hasSession == false)
        #expect(try await people.peer.session.sessionContents(with: people.ownerID) == agreed)
        transit.open()
        #expect(try await eventually { try await isLinked(people) })
        try await expectAgreement(people.fresh.session, people.peer.session, ids: (people.ownerID, people.peerID), "slow")
        await people.fresh.session.disconnect()
        await people.peer.session.disconnect()
        _ = await (slowOwner.result, slowPeer.result)
    }

    @Test(arguments: [true, false])
    func aLostConfirmationMayFinishAfterTheWindowClosed(restoredOffers: Bool) async throws {
        let people = try await restored(offeringKey: restoredOffers)
        defer { people.remove() }
        try await people.peer.session.openInvitationWindow()
        try await acceptWithoutAnswering(people)
        try await people.peer.session.closeInvitationWindow()
        let again = LoopbackConnection.pair()
        let dialer = Task { try await people.fresh.session.serve(again.0, outbound: true) }
        let listener = Task { try await people.peer.session.serve(again.1, outbound: false) }
        #expect(try await eventually { try await isLinked(people) })
        try await expectAgreement(people.fresh.session, people.peer.session, ids: (people.ownerID, people.peerID), "finished")
        await people.fresh.session.disconnect()
        await people.peer.session.disconnect()
        _ = await (dialer.result, listener.result)

        let late = try await TestDevice()
        defer { late.remove() }
        let backup = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stadeios")
        defer { try? FileManager.default.removeItem(at: backup) }
        let passphrase = UUID().uuidString
        _ = try await people.fresh.session.exportBackup(to: backup, passphrase: passphrase, pin: SyntheticPin.current)
        try await late.session.restoreBackup(from: backup, passphrase: passphrase, pin: SyntheticPin.current)
        let settled = try await people.peer.session.sessionContents(with: people.ownerID)
        let refused = LoopbackConnection.pair()
        let caller = Task { try await late.session.serve(refused.0, outbound: true) }
        await #expect(throws: ProtocolFailure.notAdmitted) { try await people.peer.session.serve(refused.1, outbound: false) }
        await #expect(throws: (any Error).self) { try await caller.value }
        #expect(try await people.peer.session.sessionContents(with: people.ownerID) == settled)
    }

    @Test func anUnprovenSubscriberStaysASubscriber() async throws {
        let people = try await restored(offeringKey: true)
        defer { people.remove() }
        try await people.peer.session.openInvitationWindow()
        try await acceptWithoutAnswering(people)
        try await people.peer.session.closeInvitationWindow()
        try await people.peer.session.edit { storage in
            var contact = try #require(try storage.contact(people.ownerID))
            contact.kind = .stadium
            try storage.save(contact)
        }
        let again = LoopbackConnection.pair()
        let dialer = Task { try await people.fresh.session.serve(again.0, outbound: true) }
        let listener = Task { try await people.peer.session.serve(again.1, outbound: false) }
        #expect(await eventually { await people.peer.session.isConnected(to: people.ownerID) })
        #expect(try await people.peer.session.look { try $0.contact(people.ownerID)?.kind } == .stadium)
        await people.fresh.session.disconnect()
        await people.peer.session.disconnect()
        _ = await (dialer.result, listener.result)
    }

    @Test(arguments: [true, false], [true, false])
    func whatWasWrittenBeforeALostConfirmationStillArrives(restoredOffers: Bool, restarts: Bool) async throws {
        let people = try await restored(offeringKey: restoredOffers)
        defer { people.remove() }
        try await people.peer.session.openInvitationWindow()
        let target = try #require(try await people.peer.session.messages(with: people.ownerID).first).id
        try await acceptWithoutAnswering(people) {
            try await people.peer.session.send("written too early", to: people.ownerID)
            try await people.peer.session.react(with: "👍", to: target, in: people.ownerID)
            _ = try await people.peer.session.createGroup(named: "Synthetic", inviting: [people.ownerID])
        }
        try await people.peer.session.send("written while apart", to: people.ownerID)
        var peer = people.peer.session
        if restarts {
            await peer.lock()
            peer = try people.peer.reopened()
            #expect(try await peer.unlock(pin: SyntheticPin.current) == .success)
        }
        try await peer.openInvitationWindow()
        let again = LoopbackConnection.pair()
        let current = peer
        let dialer = Task { try await people.fresh.session.serve(again.0, outbound: true) }
        let listener = Task { try await current.serve(again.1, outbound: false) }
        for text in ["written too early", "written while apart"] {
            #expect(try await eventually { try await people.fresh.session.messages(with: people.peerID).contains { $0.body == text } }, "\(text)")
        }
        #expect(try await eventually { try await people.fresh.session.messages(with: people.peerID).first { $0.id == target }?.peerReaction == "👍" })
        #expect(try await eventually { try await people.fresh.session.snapshot().groups.contains { $0.name == "Synthetic" } })
        #expect(try await eventually { try await peer.messages(with: people.ownerID).allSatisfy { $0.state != .sealed && $0.state != .waitingForSession } })
        await people.fresh.session.disconnect()
        await peer.disconnect()
        _ = await (dialer.result, listener.result)
    }

    @Test(arguments: [true, false])
    func aReAddReplacesASessionWhoseLostLinkWasNotNoticed(restoredOffers: Bool) async throws {
        let people = try await restored(offeringKey: restoredOffers)
        defer { people.remove() }
        let stale = LoopbackConnection.pair()
        let oldDialer = Task { try await people.old.session.serve(stale.0, outbound: true) }
        let oldListener = Task { try await people.peer.session.serve(stale.1, outbound: false) }
        #expect(await eventually { await people.peer.session.isConnected(to: people.ownerID) })
        try await people.peer.session.openInvitationWindow()
        let fresh = LoopbackConnection.pair()
        let dialer = Task { try await people.fresh.session.serve(fresh.0, outbound: true) }
        let listener = Task { try await people.peer.session.serve(fresh.1, outbound: false) }
        #expect(try await eventually { try await isLinked(people) }, "the first attempt must be accepted")
        try await expectAgreement(people.fresh.session, people.peer.session, ids: (people.ownerID, people.peerID), "replaced")
        for device in [people.old, people.fresh, people.peer] { await device.session.disconnect() }
        _ = await (oldDialer.result, oldListener.result, dialer.result, listener.result)
    }

    @Test(arguments: [true, false], [true, false])
    func crossingDialsConnectOnTheFirstAttempt(restoredOffers: Bool, isFirstContact: Bool) async throws {
        for round in 0..<5 {
            let one: TestDevice, two: TestDevice, oneID: String, twoID: String
            if isFirstContact {
                (one, two) = try await people(firstOffers: restoredOffers)
                twoID = try await one.session.accept(two.session.invitation(), alias: "").contactID
                oneID = try await two.session.accept(one.session.invitation(), alias: "").contactID
            } else {
                let people = try await restored(offeringKey: restoredOffers)
                people.old.remove()
                (one, two, oneID, twoID) = (people.fresh, people.peer, people.ownerID, people.peerID)
                try await two.session.openInvitationWindow()
            }
            defer { one.remove(); two.remove() }
            let first = LoopbackConnection.pair(), second = LoopbackConnection.pair()
            let tasks = [
                Task { try await one.session.serve(first.0, outbound: true) },
                Task { try await two.session.serve(first.1, outbound: false) },
                Task { try await two.session.serve(second.0, outbound: true) },
                Task { try await one.session.serve(second.1, outbound: false) }
            ]
            #expect(await eventually {
                let near = await one.session.isConnected(to: twoID), far = await two.session.isConnected(to: oneID)
                return near && far
            }, "round \(round) must connect")
            try await expectAgreement(one.session, two.session, ids: (oneID, twoID), "crossing \(round)")
            await one.session.disconnect()
            await two.session.disconnect()
            for wire in [first.0, first.1, second.0, second.1] { await wire.close() }
            for task in tasks { _ = await task.result }
        }
    }

    @Test(arguments: [true, false])
    func onlyOneOfTwoCrossingDialsLetsAnOlderPeerChangeItsKeys(restoredOffers: Bool) async throws {
        let people = try await restored(offeringKey: restoredOffers)
        defer { people.remove() }
        try await people.peer.session.openInvitationWindow()
        let decisive: RecordType = restoredOffers ? .kemOffer : .auth
        let gate = Gate()
        let first = LoopbackConnection.pair(), second = LoopbackConnection.pair()
        let held = SelectiveConnection(wire: first.0, beforeReceiving: { if ![.hello, .auth].contains($0) { await gate.pass() } })
        let dialer = Task { try await people.fresh.session.serve(held, outbound: true) }
        let listener = Task { try await people.peer.session.serve(first.1, outbound: false) }
        #expect(await eventually { first.0.sent.contains { $0.type == decisive } && first.1.sent.contains { $0.type == .auth } })
        try await Task.sleep(for: .milliseconds(100))

        let crossing = Task { try await people.peer.session.serve(second.0, outbound: true) }
        let answering = Task { try await people.fresh.session.serve(second.1, outbound: false, stepLimit: .seconds(2)) }
        _ = await (crossing.result, answering.result)
        #expect(!second.1.sent.contains { $0.type == decisive })
        gate.open()
        #expect(try await eventually { try await isLinked(people) })
        try await expectAgreement(people.fresh.session, people.peer.session, ids: (people.ownerID, people.peerID), "crossing")
        for device in [people.fresh, people.peer] { await device.session.disconnect() }
        for wire in [first.0, first.1, second.0, second.1] { await wire.close() }
        _ = await (dialer.result, listener.result)
    }

    @Test(arguments: [true, false])
    func aSilentConnectionInTheSameNameOnlyDelaysTheRealOne(restoredOffers: Bool) async throws {
        let people = try await restored(offeringKey: restoredOffers)
        defer { people.remove() }
        try await people.peer.session.openInvitationWindow()
        let silent = LoopbackConnection.pair(), real = LoopbackConnection.pair()
        let gate = Gate()
        let mute = SelectiveConnection(wire: silent.0, beforeSending: { if $0 != .hello { await gate.pass() } })
        let impostor = Task { try await people.peer.session.serve(mute, outbound: true) }
        let waiting = Task { try await people.fresh.session.serve(silent.1, outbound: false) }
        #expect(await eventually { silent.1.sent.contains { $0.type == .auth } })
        let dialer = Task { try await people.peer.session.serve(real.0, outbound: true) }
        let listener = Task { try await people.fresh.session.serve(real.1, outbound: false) }
        #expect(try await eventually { try await isLinked(people) })
        try await expectAgreement(people.fresh.session, people.peer.session, ids: (people.ownerID, people.peerID), "real")
        await silent.0.close()
        gate.open()
        for device in [people.fresh, people.peer] { await device.session.disconnect() }
        for wire in [silent.0, silent.1, real.0, real.1] { await wire.close() }
        _ = await (impostor.result, waiting.result, dialer.result, listener.result)
    }
}

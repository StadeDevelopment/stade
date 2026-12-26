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
        let slow = LoopbackConnection.pair()
        let held = InterceptedConnection(wire: slow.1, beforeSend: {
            guard $0 == .kemOffer else { return }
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
}

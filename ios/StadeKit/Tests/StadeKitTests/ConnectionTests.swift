import Foundation
import Testing
@testable import StadeKit

@Suite("Connections")
struct ConnectionTests {
    private actor Attempts {
        private(set) var statuses = [DialAttempt.Status]()
        private(set) var numbers = [Int]()

        func add(_ attempt: DialAttempt) {
            statuses.append(attempt.status)
            numbers.append(attempt.number)
        }
    }

    private func meet(_ left: TestDevice, _ right: TestDevice) async throws -> (left: String, right: String) {
        let peer = try await left.session.accept(right.session.invitation(), alias: "").contactID
        try await right.session.openInvitationWindow()
        let served = connect(left, right)
        #expect(try await eventually { try await left.session.contact(peer)?.isConnected == true })
        let owner = try await left.identity.stadeID
        #expect(try await eventually { try await right.session.contact(owner)?.hasSession == true })
        await left.session.disconnect()
        for task in served { await task.value }
        return (owner, peer)
    }

    private func connect(_ left: TestDevice, _ right: TestDevice) -> [Task<Void, Never>] {
        let (near, far) = LoopbackConnection.pair()
        return [Task { try? await left.session.serve(near, outbound: true) }, Task { try? await right.session.serve(far, outbound: false) }]
    }

    @Test func remainingAttemptsAreCountedDownToTheWait() async throws {
        let device = try await TestDevice("a")
        defer { device.remove() }
        #expect(await device.session.attemptsBeforeLockout == 3)
        await device.session.lock()
        for left in [2, 1] {
            #expect(try await device.session.unlock(pin: SyntheticPin.wrong) == .wrong)
            #expect(await device.session.attemptsBeforeLockout == left)
        }
        let until = device.clock.now + 5000
        #expect(try await device.session.unlock(pin: SyntheticPin.wrong) == .lockedOut(untilMillis: until))
        #expect(await device.session.attemptsBeforeLockout == 0)
        device.clock.advance(seconds: 6)
        #expect(try await device.session.unlock(pin: SyntheticPin.current) == .success)
        #expect(await device.session.attemptsBeforeLockout == 3)
    }

    @Test(arguments: [(Hello.currentProtocol + 1, true), (Hello.currentProtocol - 1, false)])
    func aContactWithAnotherVersionIsReported(version: Int, isNewer: Bool) async throws {
        let left = try await TestDevice("Ayşe"), right = try await TestDevice("Bora"), stranger = try await TestDevice("Can")
        defer { left.remove(); right.remove(); stranger.remove() }
        let ids = try await meet(left, right)
        for (device, isKnown) in [(stranger, false), (right, true)] {
            let (near, far) = LoopbackConnection.pair()
            let owner = try await device.session.look { $0.owner }
            var hello = Hello(owner: owner, ephemeral: try .generate(), nonce: Data(repeating: 1, count: 32))
            hello.protocolVersion = version
            hello.commitment = try hello.transcriptCommitment()
            try await far.send(try WireRecord(type: .hello, payload: hello.json).encoded())
            let failure = isKnown ? ProtocolFailure.versionMismatch(peerIsNewer: isNewer) : .notAdmitted
            await #expect(throws: failure) { try await left.session.serve(near, outbound: false) }
            #expect(try await left.session.snapshot().versionMismatch == (isKnown ? VersionMismatch(contactID: ids.right, peerIsNewer: isNewer) : nil))
        }
        let served = connect(left, right)
        #expect(try await eventually { try await left.session.snapshot().versionMismatch == nil })
        #expect(try await left.session.contact(ids.right)?.isConnected == true)
        await left.session.noteVersionMismatch(with: ids.right, peerIsNewer: isNewer)
        #expect(try await left.session.snapshot().versionMismatch == VersionMismatch(contactID: ids.right, peerIsNewer: isNewer))
        await left.session.clearVersionMismatch()
        #expect(try await left.session.snapshot().versionMismatch == nil)
        await left.session.disconnect()
        for task in served { await task.value }
    }

    @Test func addressesAreReplacedOnlyByTheSamePerson() async throws {
        let left = try await TestDevice("Ayşe"), right = try await TestDevice("Bora"), other = try await TestDevice("Can")
        defer { left.remove(); right.remove(); other.remove() }
        let old = "lan://192.168.1.2:47999", new = "lan://192.168.1.3:47999"
        let peer = try await left.session.accept(right.session.invitation(addresses: [old]), alias: "").contactID
        #expect(try await left.session.addresses(of: peer) == [old])
        #expect(try await left.session.updateAddresses(of: peer, from: "STADE2-") == .invalidInvitation)
        #expect(try await left.session.updateAddresses(of: peer, from: other.session.invitation(addresses: [new])) == .differentPerson)
        #expect(try await left.session.updateAddresses(of: peer, from: right.session.invitation()) == .noAddress)
        #expect(try await left.session.addresses(of: peer) == [old])
        #expect(try await left.session.updateAddresses(of: peer, from: " \(right.session.invitation(addresses: [new]))\n") == .updated)
        #expect(try await left.session.addresses(of: peer) == [new])
        try await left.session.clearAddresses(of: peer)
        #expect(try await left.session.addresses(of: peer).isEmpty)
    }

    @Test func everyDialIsReportedAndCanBeRetriedAtOnce() async throws {
        let net = OnionTestNet(), attempts = Attempts()
        let left = try await TestDevice("Ayşe"), right = try await TestDevice("Bora")
        defer { left.remove(); right.remove() }
        let near = TestOnionNetwork(net), far = TestOnionNetwork(net)
        let address = try await right.session.onionAddress().text
        let peer = try await left.session.accept(right.session.invitation(addresses: [address]), alias: "").contactID
        try await right.session.openInvitationWindow()
        var policy = OnionLinkPolicy()
        policy.check = .milliseconds(10)
        let link = OnionLink(session: left.session, network: near, policy: policy)
        let running = Task {
            await link.run { contact, attempt in
                if contact == peer, attempt.address == address { await attempts.add(attempt) }
            } onState: { _ in }
        }
        await near.show(.online)
        #expect(await eventually { await attempts.statuses == [.trying, .unreachable] })
        try await Task.sleep(for: .milliseconds(100))
        #expect(await attempts.statuses.count == 2)
        let answering = OnionLink(session: right.session, network: far, policy: policy)
        let served = Task { await answering.run { _ in } }
        await far.show(.online)
        try await Task.sleep(for: .milliseconds(200))
        await link.retry(peer)
        #expect(await eventually { await attempts.statuses == [.trying, .unreachable, .trying, .verifying, .connected] })
        #expect(await attempts.numbers == [1, 1, 1, 1, 1])
        running.cancel()
        served.cancel()
        await near.stop()
        await far.stop()
        await left.session.disconnect()
        await running.value
        await served.value
    }
}

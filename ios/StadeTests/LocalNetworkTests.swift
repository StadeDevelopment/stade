import Foundation
import StadeCrypto
import StadeKit
import StadeSecurity
import Testing
import UIKit
@testable import Stade

@MainActor
@Suite("Local connection in the app", .serialized)
struct LocalNetworkTests {
    struct Device {
        let model: AppModel
        let pins = SyntheticPins()
        let clock = ManualClock()

        @MainActor init(_ name: String, port: UInt16) async {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)
            model = AppModel(
                directory: { directory }, deviceSecret: MemoryDeviceSecret(), biometrics: MemoryBiometricVault(),
                network: LocalTransport(port: port, loopbackOnly: true),
                defaults: UserDefaults(suiteName: "stade-tests-" + UUID().uuidString)!, clock: clock.clock
            )
            await model.open()
            await model.create(pin: pins.current, nickname: name)
        }
    }

    private func soon(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func isListening(_ model: AppModel) -> Bool { !model.localAddresses.isEmpty }

    @Test func localConnectionIsOffUntilTurnedOnAndStopsWithTheLock() async {
        let device = await Device("Alice", port: 47_620), model = device.model
        #expect(model.localNetwork == .off)
        #expect(await model.connect(to: "127.0.0.1:47629", contactID: "x") == .failed)
        await model.allowLocalConnections(true)
        #expect(await soon { isListening(model) })
        #expect(await model.makeInvitation().hasPrefix("STADE2-"))
        model.lockNow()
        #expect(model.localNetwork == .off)
        #expect(await soon { model.stage == .locked })
        await model.unlock(pin: device.pins.current)
        #expect(await soon { isListening(model) })
        await model.perform { try await $0.update { $0.autoLockSeconds = 300 } }
        model.enterBackground()
        #expect(model.stage == .unlocked && model.localNetwork == .off)
        model.enterForeground()
        #expect(await soon { isListening(model) })
        await model.allowLocalConnections(false)
        #expect(model.localNetwork == .off)
        await model.wipe()
    }

    @Test func twoAppsConnectAndTheScreenDataFollows() async throws {
        let alice = await Device("Alice", port: 47_630).model, bob = await Device("Bob", port: 47_640).model
        await alice.allowLocalConnections(true)
        await bob.allowLocalConnections(true)
        #expect(await soon { isListening(alice) && isListening(bob) })
        let address = try #require(bob.localAddresses.first)
        #expect(await alice.accept(await bob.makeInvitation(), alias: "") == .added("Bob"))
        let bobID = try #require(alice.snapshot.chats.first?.id), aliceID = try #require(alice.snapshot.identity?.stadeID)
        #expect(await alice.perform { try await $0.contact(bobID) }??.localAddress == address)
        #expect(await alice.connect(to: "example.org", contactID: bobID) == .invalidAddress)
        #expect(await alice.connect(to: "127.0.0.1:47649", contactID: bobID) == .unreachable)
        #expect(await alice.connect(to: address.shortText, contactID: bobID) == .refused)
        #expect(bob.snapshot.chats.isEmpty)
        await bob.perform { try await $0.openInvitationWindow() }
        #expect(await alice.connect(to: address.shortText, contactID: bobID) == .connected)
        #expect(alice.snapshot.chats.first?.isConnected == true)
        #expect(await soon { bob.snapshot.chats.first?.isConnected == true })
        let revision = bob.revision
        #expect(await alice.send("merhaba", to: bobID) == nil)
        #expect(await soon { bob.snapshot.chats.first?.preview?.text == "merhaba" && bob.snapshot.unread == 1 })
        #expect(bob.revision > revision)
        #expect(await bob.connect(to: alice.localAddresses[0].shortText, contactID: aliceID) == .connected)
        bob.lockNow()
        #expect(await soon { alice.snapshot.chats.first?.isConnected == false })
        await alice.wipe()
        await bob.wipe()
    }

    @Test func theAddressInAnInvitationIsEnoughOnTheSameNetwork() async throws {
        let alice = await Device("Alice", port: 47_670).model, bob = await Device("Bob", port: 47_680).model
        await alice.allowLocalConnections(true)
        await bob.allowLocalConnections(true)
        #expect(await soon { isListening(alice) && isListening(bob) })
        let code = await bob.makeInvitation()
        await bob.perform { try await $0.openInvitationWindow() }
        guard case .joining = await alice.answerInvitation(code, alias: "") else { return #expect(Bool(false)) }
        #expect(await soon { alice.snapshot.chats.first?.isConnected == true && bob.snapshot.chats.first?.isConnected == true })
        await alice.wipe()
        await bob.wipe()
    }

    @Test func aKnownContactIsReachedWhenTheLocalNetworkStarts() async throws {
        let alice = await Device("Alice", port: 47_690).model, bob = await Device("Bob", port: 47_700).model
        await bob.allowLocalConnections(true)
        #expect(await soon { isListening(bob) })
        #expect(await alice.accept(await bob.makeInvitation(), alias: "") == .added("Bob"))
        await bob.perform { try await $0.openInvitationWindow() }
        #expect(alice.snapshot.chats.first?.isConnected == false)
        await alice.allowLocalConnections(true)
        #expect(await soon { alice.snapshot.chats.first?.isConnected == true && bob.snapshot.chats.first?.isConnected == true })
        await alice.wipe()
        await bob.wipe()
    }

    @Test func anotherPersonAtTheAddressIsRefused() async throws {
        let alice = await Device("Alice", port: 47_650).model, mallory = await Device("Mallory", port: 47_660).model
        await alice.allowLocalConnections(true)
        await mallory.allowLocalConnections(true)
        await mallory.perform { try await $0.openInvitationWindow() }
        #expect(await soon { isListening(alice) && isListening(mallory) })
        let bob = try LocalIdentity.generate(nickname: "Bob", createdAt: 0)
        #expect(await alice.accept(try Invitation.create(owner: bob, addresses: []), alias: "") == .added("Bob"))
        #expect(await alice.connect(to: mallory.localAddresses[0].text, contactID: bob.id) == .differentPerson)
        #expect(mallory.snapshot.chats.isEmpty)
        await alice.wipe()
        await mallory.wipe()
    }
}

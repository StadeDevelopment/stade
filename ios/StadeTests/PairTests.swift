import Foundation
import StadeKit
import Testing
import UIKit
@testable import Stade

@MainActor
@Suite("Two simulators", .serialized)
struct PairTests {
    private static let environment = ProcessInfo.processInfo.environment
    nonisolated static let isPaired = ProcessInfo.processInfo.environment["STADE_PAIR_DIRECTORY"] != nil

    private let folder = URL(fileURLWithPath: environment["STADE_PAIR_DIRECTORY"] ?? "/dev/null")
    private let isCaller = environment["STADE_PAIR_ROLE"] == "caller"

    private func soon(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<1200 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    private func write(_ name: String, _ text: String) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    private func read(_ name: String) async throws -> String {
        let file = folder.appendingPathComponent(name)
        #expect(await soon { FileManager.default.fileExists(atPath: file.path) })
        return String(decoding: try Data(contentsOf: file), as: UTF8.self)
    }

    private func messages(_ model: AppModel, _ id: String) async -> [ChatMessage] {
        await model.perform { try await $0.messages(with: id) } ?? []
    }

    @Test(.enabled(if: isPaired)) func twoAppsTalkOverTheRealLocalConnection() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)
        let pins = SyntheticPins()
        let model = AppModel(
            directory: { directory }, deviceSecret: MemoryDeviceSecret(), biometrics: MemoryBiometricVault(),
            defaults: UserDefaults(suiteName: "stade-tests-" + UUID().uuidString)!, clock: ManualClock().clock
        )
        await model.open()
        await model.create(pin: pins.current, nickname: isCaller ? "Alice" : "Bob")
        await model.allowLocalConnections(true)
        #expect(await soon { !model.localAddresses.isEmpty })
        #expect(model.localAddresses.allSatisfy { !$0.text.contains("127.0.0.1") })
        if isCaller { try await call(model) } else { try await answer(model, pins) }
        await model.wipe()
    }

    private func call(_ model: AppModel) async throws {
        #expect(await model.accept(try await read("invite"), alias: "") == .added("Bob"))
        let id = try #require(model.snapshot.chats.first?.id)
        let address = try #require(await model.perform { try await $0.contact(id) }??.localAddress)
        #expect(await model.connect(to: address.shortText, contactID: id) == .connected)
        #expect(await model.send("Hello from Alice", to: id) == nil)
        #expect(await soon { await messages(model, id).contains { $0.body == "Hello from Bob" } })
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 600)).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        }
        #expect(await model.send("A picture", with: try MessageImage(preparing: picture), to: id) == nil)
        #expect(await soon { await messages(model, id).filter(\.isOutgoing).allSatisfy { $0.state == .delivered } })
        _ = try await read("locked")
        #expect(await soon { model.snapshot.chats.first?.isConnected == false })
        #expect(await model.send("While Bob was locked", to: id) == nil)
        try write("queued", "1")
        _ = try await read("unlocked")
        #expect(await soon { await model.connect(to: address.shortText, contactID: id) == .connected })
        #expect(await soon { await messages(model, id).filter(\.isOutgoing).allSatisfy { $0.state == .delivered } })
        _ = try await read("finished")
    }

    private func answer(_ model: AppModel, _ pins: SyntheticPins) async throws {
        await model.perform { try await $0.openInvitationWindow() }
        try write("invite", await model.makeInvitation())
        #expect(await soon { model.snapshot.chats.first?.isConnected == true })
        let id = try #require(model.snapshot.chats.first?.id)
        #expect(model.snapshot.chats.first?.nickname == "Alice")
        #expect(await soon { await messages(model, id).contains { $0.body == "Hello from Alice" } })
        #expect(await model.send("Hello from Bob", to: id) == nil)
        #expect(await soon { await messages(model, id).contains { $0.content.caption == "A picture" && $0.content.imageData != nil } })
        #expect(await soon { await messages(model, id).filter(\.isOutgoing).allSatisfy { $0.state == .delivered } })
        model.lockNow()
        #expect(await soon { model.stage == .locked })
        try write("locked", "1")
        _ = try await read("queued")
        await model.unlock(pin: pins.current)
        #expect(await soon { !model.localAddresses.isEmpty })
        try write("unlocked", "1")
        #expect(await soon { await messages(model, id).contains { $0.body == "While Bob was locked" } })
        try write("finished", "1")
    }
}

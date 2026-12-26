import Foundation
import StadeKit
import StadeUI
import SwiftUI
import Testing
import UIKit
@testable import Stade

@MainActor
@Suite("System wiring", .serialized)
struct SystemTests {
    private let pins = SyntheticPins()
    private let recorded = RecordedNotifications()
    private let defaults = UserDefaults(suiteName: "stade-tests-" + UUID().uuidString)!
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)

    private func makeModel(onion: (any OnionNetwork)? = nil) async -> AppModel {
        let directory = directory
        let model = AppModel(
            directory: { directory }, deviceSecret: MemoryDeviceSecret(), biometrics: MemoryBiometricVault(), onion: onion, defaults: defaults,
            notifier: MessageNotifier(recorded), clock: ManualClock().clock
        )
        model.language = .english
        await model.open()
        await model.create(pin: pins.current, nickname: "Synthetic")
        return model
    }

    private func code(_ name: String = "Bora", addresses: [String] = []) throws -> String {
        try Invitation.create(owner: .generate(nickname: name, createdAt: 0), addresses: addresses)
    }

    private func soon(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<500 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func everyAnswerToAnInvitationHasTheOriginalWords() async throws {
        let model = await makeModel()
        #expect(await model.answerInvitation("HELLO", alias: "x") == .refused(model.strings(.inviteMissingPrefix, "HELLO")))
        let own = try #require(await model.perform { try await $0.invitation() })
        #expect(await model.answerInvitation(own, alias: "x") == .refused(model.strings(.inviteOwn)))
        let quiet = try code()
        #expect(await model.answerInvitation(" \(quiet)\n", alias: "Work") == .waiting(model.strings(.inviteAcceptedNoAddr)))
        let id = try Invitation.parse(quiet).get().stadeID
        #expect(await model.answerInvitation(quiet, alias: "Work") == .known(model.strings(.alreadyAdded, id)))
        let near = "lan://192.168.1.9:47999"
        let answer = await model.answerInvitation(try code("Can", addresses: [near]), alias: "Can")
        guard case .joining(let progress) = answer else {
            Issue.record("\(answer)")
            return
        }
        #expect(progress.name == "Can" && progress.addresses == [near] && progress.isLocalOnly && !model.isJoined(progress))
    }

    @Test func dialLinesFollowTheTransports() async throws {
        let onion = StagedOnionNetwork()
        let model = await makeModel(onion: onion)
        let far = "tor://" + String(repeating: "a", count: 56) + ".onion:5901", near = "lan://192.168.1.9:47999"
        let progress = InviteProgress(contactID: "STADE-TEST", name: "Bora", addresses: [near, far])
        let strings = model.strings
        func details() -> [String] { model.dialLines(progress).map { $0.components(separatedBy: "…  —  ").last ?? "" } }
        #expect(details() == [strings(.dialTransportNotReady), strings(.dialTransportNotReady)])
        #expect(await soon { await onion.calls == ["start"] })
        await onion.show(.starting(percent: 40))
        #expect(await soon { details().last == strings(.dialTransportStarting, "Connecting to Tor… 40%") })
        await onion.show(.online)
        #expect(await soon { details().last == strings(.dialQueued) })
        func note(_ status: DialAttempt.Status) { model.note(DialAttempt(address: far, status: status, number: 2), for: "STADE-TEST") }
        note(.trying)
        #expect(details() == [strings(.dialConnectingVia, "Tor", 2), strings(.dialTransportNotReady)])
        model.dials.settle(far, for: "STADE-TEST")
        #expect(details().first == strings(.dialConnectFailedRetry, strings(.dialUnreachableTimeout)))
        note(.verifying)
        #expect(details().first == strings(.dialHandshaking))
        model.dials.settle(far, for: "STADE-TEST")
        #expect(details().first == strings(.dialHandshakeFailedRetry))
        note(.connected)
        model.dials.settle(far, for: "STADE-TEST")
        #expect(details().first == strings(.dialConnectedOk))
        #expect(model.masked(far) == strings(.addrRemoteNetwork, "a", "n") && model.masked(near) == strings(.addrLocalNetwork))
        model.lockNow()
        #expect(model.dials.attempts.isEmpty)
        note(.trying)
        #expect(model.dials.attempts.isEmpty)
    }

    @Test func theTorSwitchIsKeptAndStopsTheService() async throws {
        let onion = StagedOnionNetwork()
        let model = await makeModel(onion: onion)
        #expect(await soon { await onion.calls == ["start"] })
        await model.allowTor(false)
        #expect(model.onionState == .off && model.onionAddress == nil && !model.snapshot.settings.platform.torEnabled)
        #expect(await soon { await onion.calls.last == "stop" })
        model.lockNow()
        #expect(await soon { model.stage == .locked })
        await model.unlock(pin: pins.current)
        #expect(await onion.calls.count { $0 == "start" } == 1)
        await model.allowTor(true)
        #expect(model.onionAddress != nil)
        #expect(await soon { await onion.calls.count { $0 == "start" } == 2 })
    }

    @Test func aNotificationOpensItsChatOnlyAfterUnlocking() async throws {
        let model = await makeModel(), notifier = try #require(model.notifier)
        #expect(await soon { recorded.asked == 1 })
        _ = await model.accept(try code(), alias: "")
        let id = try #require(model.snapshot.chats.first?.id)
        model.lockNow()
        #expect(await soon { model.stage == .locked })
        notifier.openRequest = id
        model.openNotifiedChat()
        #expect(model.path.isEmpty && notifier.openRequest == id)
        await model.unlock(pin: pins.current)
        model.openNotifiedChat()
        #expect(model.path == [.chat(id)] && notifier.openRequest == nil)
        #expect(recorded.removed.contains(LocalNotification.id(of: id)))
        notifier.openRequest = "STADE-GONE-GONE-GONE"
        model.openNotifiedChat()
        #expect(model.path == [.chat(id)])
        for route in [Route.chat("STADE-A"), .group("a"), .stadium("b")] { #expect(route.chatKey.flatMap(Route.init(chatKey:)) == route) }
        #expect(Route(chatKey: "other") == nil && Route.settings.chatKey == nil)
    }

    @Test func aWipeLeavesNoSystemTraces() async throws {
        let model = await makeModel()
        PlatformPreferences(defaults: defaults).scramblesKeypad = true
        model.note(DialAttempt(address: "lan://192.168.1.9:1", status: .trying), for: "x")
        await model.wipe()
        #expect(!PlatformPreferences(defaults: defaults).scramblesKeypad)
        #expect(recorded.cleared > 0 && recorded.shortcuts.isEmpty && model.dials.attempts.isEmpty)
        #expect(model.stage == .onboarding)
    }

    @Test func remainingAttemptsAreNamed() async throws {
        let model = await makeModel()
        model.lockNow()
        #expect(await soon { model.stage == .locked })
        for left in [2, 1] {
            await model.unlock(pin: pins.wrong)
            #expect(model.unlockMessage == .wrongPin && model.attemptsLeft == left)
        }
        await model.unlock(pin: pins.wrong)
        #expect(model.lockoutUntil != nil)
    }

    @Test func addressesOfAContactCanBeReplacedAndCleared() async throws {
        let model = await makeModel()
        let owner = try LocalIdentity.generate(nickname: "Bora", createdAt: 0)
        _ = await model.accept(try Invitation.create(owner: owner, addresses: []), alias: "")
        let id = try #require(model.snapshot.chats.first?.id), address = "lan://192.168.1.9:47999"
        #expect(await model.updateAddresses(of: id, from: try code(addresses: [address])) == .differentPerson)
        #expect(await model.updateAddresses(of: id, from: try Invitation.create(owner: owner, addresses: [address])) == .updated)
        #expect(try await model.session?.addresses(of: id) == [address])
        #expect(await model.clearAddresses(of: id))
        #expect(try await model.session?.addresses(of: id) == [])
    }

    @Test func aCheckedBackupIsDescribed() async throws {
        let model = await makeModel(), phrase = UUID().uuidString
        guard case .ready(let file) = await model.exportBackup(passphrase: phrase, pin: pins.current) else {
            Issue.record("the backup was not written")
            return
        }
        let text = model.describe(await model.verifyBackup(file, passphrase: phrase))
        #expect(text.hasPrefix("This backup is sound.") && text.contains(model.strings(.backupVerifyOkNoOnion)))
        #expect(model.describe(await model.verifyBackup(file, passphrase: UUID().uuidString)) == model.strings(.backupWrongPassphrase))
        model.forgetBackups()
    }

    @Test func sharedPicturesBecomeStickers() async throws {
        let model = await makeModel(), inbox = SharedInbox()
        let folder = URL.documentsDirectory.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(UUID().uuidString + ".png")
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        try picture.write(to: file)
        await inbox.receive(file)
        #expect(await model.importSharedStickers(inbox)?.added == 1)
        #expect(inbox.stickers.isEmpty)
        #expect(await model.importSharedStickers(inbox) == nil)
    }

    @Test func newScreensAreDrawnInEveryLanguage() async throws {
        let model = await makeModel()
        _ = await model.accept(try code(addresses: ["lan://192.168.1.9:47999"]), alias: "")
        let id = try #require(model.snapshot.chats.first?.id)
        let pending = AppModel.PendingInvitation.code(try code("Can", addresses: ["lan://192.168.1.9:47999"]))
        await model.session?.noteVersionMismatch(with: id, peerIsNewer: true)
        await model.perform { _ in }
        #expect(model.snapshot.versionMismatch != nil)
        for locale in AppLocale.allCases {
            model.language = locale
            func record(_ name: String, _ view: some View) async throws {
                let shown = try Snapshotter(view.modifier(TextEnvironment(strings: model.strings)).environment(model), dark: locale == .korean)
                try await shown.record("system-\(name)-\(locale.rawValue)")
                shown.close()
            }
            model.show(nil)
            try await record("chats", RootView())
            model.show(.settings)
            try await record("settings", RootView())
            model.show(nil)
            model.tab = .add
            try await record("add", RootView())
            model.show(nil)
            try await record("incoming", IncomingInviteDialog(pending: pending) {})
            try await record("banner", VStack {
                VersionBanner()
                StadeyRow()
                ConnectionCard(contactID: id, notice: .constant(nil))
            })
            try await record("transports", TransportsScreen())
            try await record("language", LanguageScreen())
        }
        await model.dismissVersionNotice()
        #expect(model.snapshot.versionMismatch == nil)
    }
}

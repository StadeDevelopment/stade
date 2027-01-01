import Foundation
import StadeCrypto
import StadeSecurity
import StadeUI
import SwiftUI
import Testing
import UIKit
@testable import Stade
@testable import StadeKit

@MainActor
final class WipeWitness: NotificationPresenting {
    var items = [ChatShortcut(key: "STADE-OLD", title: "Ada")]
    var onClear: () -> Void = {}

    func requestAccess() async {}
    func show(_ notification: LocalNotification) {}
    func remove(_ identifiers: [String]) {}
    func removeAll() { onClear() }
    func currentShortcuts() -> [ChatShortcut] { items }
    func setShortcuts(_ shortcuts: [ChatShortcut]) { items = shortcuts }
}

actor DialRecorder: Transport {
    private(set) var dialled = [String]()

    func start() async throws -> AsyncStream<any PeerConnection> { AsyncStream.makeStream(of: (any PeerConnection).self).stream }
    func stop() async {}
    func addresses() async -> [String] { ["lan://192.168.1.2:47999"] }
    func connect(to address: String) async throws -> any PeerConnection {
        dialled.append(address)
        throw TransportFailure.unreachable
    }
}

final class CountingBiometrics: BiometricVault, @unchecked Sendable {
    private let vault = MemoryBiometricVault()
    private let lock = NSLock()
    private var count = 0

    var retrievals: Int { lock.withLock { count } }
    func availability() -> BiometricAvailability { vault.availability() }
    func holdsSecret() -> Bool { vault.holdsSecret() }
    func enroll(_ secret: SecretBytes, reason: String) async -> BiometricEnrollment { await vault.enroll(secret, reason: reason) }
    func retrieve(reason: String) async -> BiometricOutcome {
        lock.withLock { count += 1 }
        return await vault.retrieve(reason: reason)
    }
    func clear() -> Bool { vault.clear() }
}

@MainActor
@Suite("Audit findings", .serialized)
struct AuditTests {
    private let pins = SyntheticPins()
    private let recorded = RecordedNotifications()
    private let biometrics = CountingBiometrics()
    private let network = DialRecorder()
    private let clock = ManualClock()
    private let board = UIPasteboard.withUniqueName()
    private let defaults = UserDefaults(suiteName: "stade-tests-" + UUID().uuidString)!
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)

    private func makeModel(_ presenter: (any NotificationPresenting)? = nil) async -> AppModel {
        let directory = directory
        let model = AppModel(
            directory: { directory }, deviceSecret: MemoryDeviceSecret(), biometrics: biometrics, network: network, defaults: defaults,
            notifier: MessageNotifier(presenter ?? recorded), clipboard: Clipboard(board), clock: clock.clock
        )
        model.language = .english
        await model.open()
        await model.create(pin: pins.current, nickname: "Synthetic")
        return model
    }

    private func soon(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<500 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    private func lock(_ model: AppModel) async {
        model.lockNow()
        #expect(await soon { model.stage == .locked })
        try? await Task.sleep(for: .milliseconds(50))
    }

    private func code(_ name: String = "Bora", addresses: [String] = []) throws -> String {
        try Invitation.create(owner: .generate(nickname: name, createdAt: 0), addresses: addresses)
    }

    private func showEverything(_ model: AppModel) async {
        await model.perform { try await $0.update { $0.platform.notificationsHideContent = false } }
        recorded.shown = []
    }

    @Test func faceIDIsNotAskedDuringALockout() async throws {
        let model = await makeModel()
        #expect(await model.enableBiometrics(pin: pins.current) == .done)
        await lock(model)
        for _ in 0..<3 { await model.unlock(pin: pins.wrong) }
        let until = try #require(model.lockoutUntil)
        await model.unlockWithBiometrics()
        #expect(biometrics.retrievals == 0 && model.stage == .locked)
        await model.unlock(pin: pins.wrong)
        #expect(model.stage == .locked && model.unlockMessage == nil)
        #expect(try #require(model.lockoutUntil) >= until)
    }

    @Test func theDuressPinWorksDuringALockout() async throws {
        let model = await makeModel()
        #expect(await model.setDuressPin(pins.duress, current: pins.current) == .done)
        await lock(model)
        for _ in 0..<3 { await model.unlock(pin: pins.wrong) }
        #expect(model.lockoutUntil != nil)
        await model.unlock(pin: pins.duress)
        #expect(model.stage == .onboarding && !model.showsFailure)
    }

    @Test func aWipeForgetsAnOpenedInvitation() async throws {
        let model = await makeModel()
        #expect(await model.setDuressPin(pins.duress, current: pins.current) == .done)
        await lock(model)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stadeid")
        try Data(try code().utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        model.receive(file)
        #expect(model.pendingInvitation != nil)
        await model.unlock(pin: pins.duress)
        #expect(model.stage == .onboarding && model.pendingInvitation == nil)
    }

    @Test func systemTracesGoBeforeTheVault() async throws {
        let witness = WipeWitness(), model = await makeModel(witness)
        witness.items = [ChatShortcut(key: "STADE-OLD", title: "Ada")]
        var vaultExisted: Bool?
        let directory = directory
        witness.onClear = {
            let files = (try? FileManager.default.subpathsOfDirectory(atPath: directory.path)) ?? []
            if vaultExisted == nil { vaultExisted = !files.isEmpty }
        }
        await model.wipe()
        #expect(vaultExisted == true && witness.items.isEmpty)
    }

    @Test func aWipeThatWasCutShortIsFinished() async throws {
        let witness = WipeWitness(), model = await makeModel(witness)
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)
        let copied = UserDefaults(suiteName: "stade-tests-" + UUID().uuidString)!
        let directory = directory, defaults = defaults
        witness.onClear = {
            guard !FileManager.default.fileExists(atPath: copy.path) else { return }
            try? FileManager.default.copyItem(at: directory, to: copy)
            for (key, value) in defaults.dictionaryRepresentation() { copied.set(value, forKey: key) }
        }
        await model.wipe()
        #expect(try !FileManager.default.subpathsOfDirectory(atPath: copy.path).isEmpty)
        let restarted = AppModel(
            directory: { copy }, deviceSecret: MemoryDeviceSecret(), biometrics: biometrics, network: network, defaults: copied,
            notifier: MessageNotifier(recorded), clipboard: Clipboard(board), clock: clock.clock
        )
        await restarted.open()
        #expect(restarted.stage == .onboarding)
        #expect(await soon { !PlatformPreferences(defaults: copied).isWiping })
        await restarted.create(pin: pins.current, nickname: "Again")
        #expect(restarted.stage == .unlocked)
        await restarted.open()
        #expect(restarted.stage != .onboarding)
    }

    @Test func aWipeClearsOnlyWhatTheAppCopied() async {
        let model = await makeModel()
        model.copy("synthetic-id")
        #expect(board.string == "synthetic-id")
        await model.wipe()
        #expect(!board.hasStrings)
        await model.create(pin: pins.current, nickname: "Again")
        model.copy("synthetic-id")
        board.string = "somebody else"
        await model.wipe()
        #expect(board.string == "somebody else")
    }

    @Test func theGateAcceptsFaceIDOnlyForThisVault() async {
        let model = await makeModel()
        #expect(model.gateBiometrics == nil)
        #expect(await model.enableBiometrics(pin: pins.current) == .done)
        #expect(await model.confirmWithBiometrics() == .confirmed)
        _ = await biometrics.enroll(SecretBytes(copying: Data(repeating: 9, count: 32)), reason: "")
        guard case .refused = await model.confirmWithBiometrics() else { return #expect(Bool(false)) }
        #expect(!model.biometricsEnabled && model.stage == .unlocked && model.gateBiometrics == nil)
    }

    @Test func aBackupCanBeExportedWithFaceID() async throws {
        let model = await makeModel(), phrase = UUID().uuidString
        #expect(await model.exportBackupWithBiometrics(passphrase: phrase) == .cancelled)
        #expect(await model.enableBiometrics(pin: pins.current) == .done)
        #expect(await model.exportBackupWithBiometrics(passphrase: "short") == .failed)
        #expect(model.biometricsEnabled)
        guard case .ready(let file) = await model.exportBackupWithBiometrics(passphrase: phrase) else { return #expect(Bool(false)) }
        #expect(await model.checkBackup(file, passphrase: phrase) == nil)
        model.forgetBackups()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        _ = await biometrics.enroll(SecretBytes(copying: Data(repeating: 9, count: 32)), reason: "")
        guard case .refused = await model.exportBackupWithBiometrics(passphrase: phrase) else { return #expect(Bool(false)) }
        #expect(!model.biometricsEnabled && model.stage == .unlocked)
    }

    @Test func theAppStaysOpenWhileItIsInFront() async {
        let model = await makeModel()
        await model.perform { try await $0.update { $0.autoLockSeconds = 30 } }
        clock.advance(seconds: 3600)
        try? await Task.sleep(for: .milliseconds(2600))
        #expect(model.stage == .unlocked)
        model.enterBackground()
        clock.advance(seconds: 31)
        model.enterForeground()
        #expect(model.stage == .locked)
    }

    @Test func lockingThePhoneLocksTheApp() async {
        let model = await makeModel()
        await model.perform { try await $0.update { $0.autoLockSeconds = -1 } }
        model.enterBackground()
        #expect(model.stage == .unlocked)
        NotificationCenter.default.post(name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: UIApplication.shared)
        #expect(await soon { model.stage == .locked })
    }

    @Test func aNewStadiumPostIsAnnounced() async throws {
        let model = await makeModel()
        let id = try #require(await model.perform { try await $0.createStadium(named: "Bülten") })
        await model.announce(.stadiumMessage(id: id))
        #expect(recorded.shown.isEmpty)
        await showEverything(model)
        await model.announce(.stadiumMessage(id: id))
        #expect(recorded.shown.map(\.id) == [LocalNotification.id(of: ChatKey.stadium(id))])
        #expect(recorded.shown.first?.title == "Bülten" && recorded.shown.first?.chat?.key == ChatKey.stadium(id))
        recorded.shown = []
        model.show(.stadium(id))
        await model.announce(.stadiumMessage(id: id))
        model.show(nil)
        await model.perform { try await $0.setMuted(stadium: id, true) }
        await model.announce(.stadiumMessage(id: id))
        await model.perform {
            try await $0.setMuted(stadium: id, false)
            try await $0.setArchived(true, chat: id)
        }
        await model.announce(.stadiumMessage(id: id))
        #expect(recorded.shown.isEmpty)
    }

    @Test func anArchivedGroupStaysQuiet() async throws {
        let model = await makeModel()
        let id = try #require(await model.perform { try await $0.createGroup(named: "Sessiz") })
        await model.perform { try await $0.setArchived(true, chat: id) }
        #expect(model.notificationChats(model.attributes).map(\.isArchived) == [true])
        await showEverything(model)
        await model.announce(.removedFromGroup(id: id, name: "Sessiz"))
        #expect(recorded.shown.isEmpty)
    }

    @Test func aRadarContactIsDialledOnTheLocalNetwork() async throws {
        let model = await makeModel(), address = "lan://192.168.1.9:47999"
        await model.allowLocalConnections(true)
        #expect(await soon { !model.localAddresses.isEmpty })
        let invitation = try code(addresses: [address]), id = try Invitation.parse(invitation).get().stadeID
        let candidate = RadarCandidate(stadeID: id, nickname: "Bora", code: invitation, hasAddresses: true, isLocalOnly: true)
        let answer = await model.addFromRadar(candidate, model.strings)
        #expect(await soon { await network.dialled == [address] })
        #expect(answer.text == model.strings(.inviteAccepted, "Bora", 1) + "\n" + model.strings(.inviteLanOnlyWarning))
        #expect(answer.progress?.contactID == id)
    }

    @Test func aRenamedInvitationOpensLikeAnyOther() async throws {
        let model = await makeModel(), inbox = SharedInbox(), invitation = try code()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        try Data(invitation.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        await model.open(file, inbox: inbox)?.value
        #expect(model.pendingInvitation == .code(invitation))
    }

    @Test func notificationPicturesDoNotStayBehind() async throws {
        let temporary = FileManager.default.temporaryDirectory
        func pictures() -> [String] {
            ((try? FileManager.default.subpathsOfDirectory(atPath: temporary.path)) ?? []).filter { $0.contains("avatar-") }
        }
        for name in pictures() { try? FileManager.default.removeItem(at: temporary.appendingPathComponent(name)) }
        SystemNotifications().show(LocalNotification(
            id: "chat.a", title: "Ada", body: "x", chat: NotificationChat(key: "a", title: "Ada", unread: 1, preview: nil)
        ))
        try await Task.sleep(for: .seconds(2))
        #expect(pictures().isEmpty)
    }

    @Test func aRecordedScreenIsCoveredAboveEverySheet() async throws {
        let model = await makeModel()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: RootView()
            .background(WindowBridge(style: .light, strings: model.strings))
            .modifier(TextEnvironment(strings: model.strings)).environment(model))
        window.isHidden = false
        defer { window.isHidden = true }
        let sheet = UIViewController()
        sheet.modalPresentationStyle = .fullScreen
        window.rootViewController?.present(sheet, animated: false)
        func covers() -> [UIWindow] { scene.windows.filter { !$0.isHidden && $0.windowLevel > .alert && $0.rootViewController != nil } }
        #expect(covers().isEmpty)
        window.traitOverrides.sceneCaptureState = .active
        #expect(await soon { covers().count == 1 })
        try await Task.sleep(for: .milliseconds(400))
        let cover = try #require(covers().first)
        let image = UIGraphicsImageRenderer(bounds: cover.bounds).image { _ in cover.drawHierarchy(in: cover.bounds, afterScreenUpdates: true) }
        Attachment.record(try #require(image.pngData()), named: "stade-audit-captured.png")
        window.traitOverrides.sceneCaptureState = .inactive
        #expect(await soon { covers().isEmpty })
    }

    @Test func thePhoneShowsRadarAsATab() async throws {
        let model = await makeModel()
        let shown = try Snapshotter(PhoneLayout().modifier(TextEnvironment(strings: model.strings)).environment(model))
        defer { shown.close() }
        model.show(.radar)
        #expect(await soon { model.path.isEmpty && model.tab == .radar })
    }

    @Test func anInvitationIsAskedAboutOverTheOtherCreationPages() async throws {
        let model = await makeModel()
        model.create(.group)
        let shown = try Snapshotter(PhoneLayout().modifier(TextEnvironment(strings: model.strings)).environment(model))
        defer { shown.close() }
        try await Task.sleep(for: .milliseconds(300))
        model.receive(invitation: try code())
        #expect(await soon { shown.window.rootViewController?.presentedViewController != nil })
        try await shown.record("audit-invitation-over-group")
    }

    @Test(arguments: [AppLocale.english, .turkish, .arabic]) func changedScreensLookRight(locale: AppLocale) async throws {
        let model = await makeModel()
        model.language = locale
        #expect(await model.enableBiometrics(pin: pins.current) == .done)
        func show(_ view: some View, _ name: String) async throws {
            let shown = try Snapshotter(view.modifier(TextEnvironment(strings: model.strings)).environment(model))
            try await Task.sleep(for: .milliseconds(900))
            try await shown.record("audit-\(name)-\(locale.rawValue)")
            shown.close()
        }
        try await show(NavigationStack { SettingsScreen() }.modifier(MyProfileHost()), "settings")
        try await show(NavigationStack { SecurityScreen() }, "security")
        try await show(BackupDialog {}, "backup")
        try await show(PinGate(isRequired: true, biometrics: GateBiometrics(title: model.strings(.unlockWith, "Face ID"), symbol: "faceid") {
            .refused(model.strings(.biometricInvalidated, "Face ID"))
        }, onBack: {}, verify: { _ in false }) { EmptyView() }, "gate")
        try await show(StadeyScreen(), "stadey")
    }

    @Test func torThatIsSwitchedOffSaysSo() async {
        let model = await makeModel()
        await model.allowTor(false)
        #expect(model.torStatus == model.strings(.localToggleOff))
        await model.allowTor(true)
        #expect(model.torStatus == model.strings(.torOff))
    }

    @Test func helpTextsPromiseOnlyWhatThisAppHas() {
        let bridges: [AppLocale: String] = [.english: "bridges if", .turkish: "köprü desteği de", .arabic: "مع دعم الجسور", .persian: "پشتیبانی می‌کند", .korean: "브리지도 지원"]
        let shots: [AppLocale: String] = [
            .english: "block screenshots and screen recording", .turkish: "ekran görüntüsü ve ekran kaydını engelleyebilir", .arabic: "وحجب لقطات",
            .persian: "عکس و ضبط صفحه را مسدود", .korean: "스크린샷과 화면 녹화를 막고"
        ]
        for locale in AppLocale.allCases {
            let texts = StadeTexts(locale)
            #expect(!StadeyScreen.answers.contains { texts($0).contains(bridges[locale]!) || texts($0).contains(shots[locale]!) }, "\(locale)")
        }
    }
}

import Foundation
import StadeCrypto
import StadeKit
import StadeSecurity
import Testing
import UIKit
@testable import Stade

final class MemoryBiometricVault: BiometricVault, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Data?

    func availability() -> BiometricAvailability { .ready(.faceID) }
    func holdsSecret() -> Bool { lock.withLock { stored != nil } }
    func enroll(_ secret: SecretBytes, reason: String) async -> BiometricEnrollment {
        lock.withLock { stored = try? secret.withData { Data(Array($0)) } }
        return .enrolled
    }
    func retrieve(reason: String) async -> BiometricOutcome {
        guard var copy = lock.withLock({ stored }) else { return .invalidated }
        return .success(SecretBytes(consuming: &copy))
    }
    func clear() -> Bool {
        lock.withLock { stored = nil }
        return true
    }
}

final class MemoryDeviceSecret: DeviceSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Data?

    func read() throws -> SecretBytes? { lock.withLock { stored.map(SecretBytes.init(copying:)) } }
    func write(_ secret: SecretBytes) throws { try secret.withData { value in lock.withLock { stored = Data(Array(value)) } } }
    func delete() throws { lock.withLock { stored = nil } }
}

final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = 1_000_000

    func advance(seconds: Int64) { lock.withLock { value += seconds * 1000 } }
    var clock: LockClock {
        LockClock(wallMilliseconds: { self.lock.withLock { self.value } }, monotonicMilliseconds: { self.lock.withLock { self.value } })
    }
}

struct SyntheticPins {
    let current: String
    let wrong: String
    let next: String
    let duress: String

    init() {
        var pins = Set<String>()
        while pins.count < 4 { pins.insert(String((0..<6).map { _ in "0123456789".randomElement()! })) }
        let all = Array(pins)
        (current, wrong, next, duress) = (all[0], all[1], all[2], all[3])
    }
}

@MainActor
@Suite("App model", .serialized)
struct AppModelTests {
    let pins = SyntheticPins()
    let biometrics = MemoryBiometricVault()
    let deviceSecret = MemoryDeviceSecret()
    let clock = ManualClock()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)

    func makeModel() async -> AppModel {
        let directory = directory
        let defaults = UserDefaults(suiteName: "stade-tests-" + UUID().uuidString)!
        let model = AppModel(
            directory: { directory }, deviceSecret: deviceSecret, biometrics: biometrics, defaults: defaults, clock: clock.clock
        )
        await model.open()
        return model
    }

    func unlockedModel() async -> AppModel {
        let model = await makeModel()
        await model.create(pin: pins.current, nickname: "Synthetic")
        return model
    }

    func syntheticInvitation(_ name: String = "Bora") throws -> String {
        try Invitation.create(owner: LocalIdentity.generate(nickname: name, createdAt: 0), addresses: [])
    }

    func settle(_ model: AppModel) async {
        for _ in 0..<200 where model.stage != .locked { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(50))
    }

    @Test func onboardingLeadsToAnEmptyChatList() async {
        let model = await makeModel()
        #expect(model.stage == .onboarding)
        await model.create(pin: pins.current, nickname: "Synthetic")
        #expect(model.stage == .unlocked)
        #expect(model.snapshot.identity?.nickname == "Synthetic")
        #expect(model.snapshot.chats.isEmpty)
        #expect(model.localNetwork == .off && model.localAddresses.isEmpty)
        let again = await makeModel()
        #expect(again.stage == .locked)
    }

    @Test func aMessageIsKeptButNeverReportedAsSent() async throws {
        let model = await unlockedModel()
        #expect(await model.accept(try syntheticInvitation(), alias: "") == .added("Bora"))
        let id = try #require(model.snapshot.chats.first?.id)
        #expect(await model.send("merhaba", to: id) == nil)
        let messages = try #require(await model.perform { try await $0.messages(with: id) })
        #expect(messages.map(\.state) == [.waitingForSession])
        #expect(model.snapshot.chats.first?.preview?.isOutgoing == true)
        #expect(await model.send("STADE_IMG_V1:x", to: id) == .reserved)
        #expect(!model.showsFailure)
    }

    @Test func refusedInvitationsNameTheReason() async throws {
        let model = await unlockedModel()
        let own = try #require(await model.perform { try await $0.invitation() })
        #expect(await model.accept(own, alias: "") == .refused(.ownInvitation))
        #expect(await model.accept(model.snapshot.identity!.stadeID, alias: "") == .refused(.invalid(.stadeIDInstead)))
        let code = try syntheticInvitation()
        #expect(await model.accept(String(code.dropLast(40)), alias: "") != .added("Bora"))
        #expect(model.snapshot.chats.isEmpty)
        #expect(await model.accept(code, alias: "First") == .added("First"))
        #expect(await model.accept(code, alias: "Second") == .updated("Second"))
    }

    @Test func backgroundLocksImmediatelyAndClearsTheScreenData() async throws {
        let model = await unlockedModel()
        _ = await model.accept(try syntheticInvitation(), alias: "")
        model.chatPath = [model.snapshot.chats[0].id]
        model.enterBackground()
        #expect(model.stage == .locked)
        #expect(model.snapshot == SessionSnapshot())
        #expect(model.chatPath.isEmpty)
        #expect(await model.perform { try await $0.snapshot() } == nil)
        model.enterForeground()
        await settle(model)
        await model.unlock(pin: pins.wrong)
        #expect(model.unlockMessage == .wrongPin)
        #expect(model.stage == .locked)
        await model.unlock(pin: pins.current)
        #expect(model.stage == .unlocked)
        #expect(model.snapshot.chats.count == 1)
    }

    @Test func aTimeoutIsCheckedBeforeTheChatsAreShownAgain() async {
        let model = await unlockedModel()
        await model.perform { try await $0.update { $0.autoLockSeconds = 60 } }
        model.enterBackground()
        #expect(model.stage == .unlocked)
        clock.advance(seconds: 59)
        model.enterForeground()
        #expect(model.stage == .unlocked)
        model.enterBackground()
        clock.advance(seconds: 60)
        model.enterForeground()
        #expect(model.stage == .locked)
        #expect(model.snapshot == SessionSnapshot())
    }

    @Test func leavingTheAppDuringAnUnlockKeepsItLocked() async {
        let model = await unlockedModel()
        model.lockNow()
        await settle(model)
        async let attempt: Void = model.unlock(pin: pins.current)
        while !model.busy { await Task.yield() }
        model.enterBackground()
        await attempt
        #expect(model.stage == .locked)
        #expect(model.snapshot == SessionSnapshot())
    }

    @Test func threeWrongPinsStartAWait() async {
        let model = await unlockedModel()
        model.lockNow()
        await settle(model)
        for _ in 0..<3 { await model.unlock(pin: pins.wrong) }
        #expect((model.lockoutUntil ?? .distantPast) > Date())
        await model.unlock(pin: pins.current)
        #expect(model.stage == .locked)
    }

    @Test func faceIDNeedsThePinAndSurvivesAPinChange() async {
        let model = await unlockedModel()
        #expect(await model.enableBiometrics(pin: pins.wrong) == .wrongPin)
        #expect(!biometrics.holdsSecret())
        #expect(await model.enableBiometrics(pin: pins.current) == .done)
        #expect(await model.changePin(current: pins.wrong, new: pins.next) == .wrongPin)
        #expect(await model.changePin(current: pins.current, new: pins.next) == .done)
        model.lockNow()
        await settle(model)
        await model.unlockWithBiometrics()
        #expect(model.stage == .unlocked)
        model.lockNow()
        await settle(model)
        await model.unlock(pin: pins.current)
        #expect(model.stage == .locked)
        await model.unlock(pin: pins.next)
        #expect(model.stage == .unlocked)
    }

    @Test func aStaleFaceIDKeyIsDiscarded() async {
        let model = await unlockedModel()
        #expect(await model.enableBiometrics(pin: pins.current) == .done)
        _ = await biometrics.enroll(SecretBytes(copying: Data(count: 32)), reason: "")
        model.lockNow()
        await settle(model)
        await model.unlockWithBiometrics()
        #expect(model.stage == .locked)
        #expect(model.unlockMessage == .biometricInvalidated)
        #expect(!biometrics.holdsSecret())
    }

    @Test func anOpenedInvitationWaitsBehindTheLock() async throws {
        let model = await unlockedModel()
        model.lockNow()
        await settle(model)
        let code = try syntheticInvitation()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stadeid")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(code.utf8).write(to: file)
        model.receive(file)
        #expect(model.stage == .locked)
        await model.unlock(pin: pins.current)
        #expect(model.tab == .chats)
        #expect(model.snapshot.chats.isEmpty)
        #expect(model.takePendingInvitation() == .code(code))
        #expect(model.takePendingInvitation() == nil)
        try Data("not an invite".utf8).write(to: file)
        model.receive(file)
        #expect(model.takePendingInvitation() == .invalid)
    }

    @Test func lostKeysShowAProblemAndOnlyAResetRemovesData() async throws {
        _ = await unlockedModel()
        try deviceSecret.delete()
        let model = await makeModel()
        #expect(model.stage == .unreadable)
        await model.create(pin: pins.current, nickname: "Other")
        #expect(model.stage == .unreadable)
        await model.wipe()
        #expect(model.stage == .onboarding)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func wipingWhileLockedReturnsToOnboarding() async throws {
        let model = await unlockedModel()
        _ = await model.accept(try syntheticInvitation(), alias: "")
        #expect(await model.enableBiometrics(pin: pins.current) == .done)
        model.lockNow()
        await settle(model)
        await model.wipe()
        #expect(model.stage == .onboarding)
        #expect(!biometrics.holdsSecret())
        await model.create(pin: pins.next, nickname: "Fresh")
        #expect(model.snapshot.chats.isEmpty)
    }

    @Test func theDuressPinErasesEverythingWithoutAnyMessage() async throws {
        let model = await unlockedModel()
        _ = await model.accept(try syntheticInvitation(), alias: "")
        #expect(await model.enableBiometrics(pin: pins.current) == .done)
        #expect(await model.setDuressPin(pins.duress, current: pins.wrong) == .wrongPin)
        #expect(await model.setDuressPin(pins.current, current: pins.current) == .pinsMustDiffer)
        #expect(await model.setDuressPin(pins.duress, current: pins.current) == .done)
        #expect(model.snapshot.hasDuressPin)
        #expect(await model.changePin(current: pins.current, new: pins.duress) == .pinsMustDiffer)
        model.lockNow()
        await settle(model)
        await model.unlock(pin: pins.duress)
        #expect(model.stage == .onboarding)
        #expect(!model.showsFailure && model.unlockMessage == nil && model.lockoutUntil == nil)
        #expect(!biometrics.holdsSecret())
        #expect(try deviceSecret.read() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        await model.create(pin: pins.current, nickname: "Fresh")
        #expect(model.stage == .unlocked)
        #expect(!model.snapshot.hasDuressPin && model.snapshot.chats.isEmpty)
    }

    @Test func aBackupMovesTheAccountToAFreshInstall() async throws {
        let model = await unlockedModel()
        _ = await model.accept(try syntheticInvitation(), alias: "")
        let id = try #require(model.snapshot.chats.first?.id), passphrase = UUID().uuidString
        #expect(await model.send("kept", to: id) == nil)
        #expect(await model.exportBackup(passphrase: passphrase, pin: pins.wrong) == .wrongPin)
        guard case .ready(let file) = await model.exportBackup(passphrase: passphrase, pin: pins.current) else {
            Issue.record("no backup")
            return
        }
        #expect(file.pathExtension == BackupFile.fileExtension)
        let elsewhere = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        try FileManager.default.copyItem(at: file, to: elsewhere)
        model.lockNow()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        await settle(model)
        let identity = await { await model.unlock(pin: pins.current); return model.snapshot.identity }()
        await model.wipe()
        #expect(model.stage == .onboarding)
        let copy = try #require(await model.importBackup(elsewhere))
        #expect(await model.checkBackup(copy, passphrase: "wrong passphrase") == .wrongPassphrase)
        #expect(await model.restore(copy, passphrase: "wrong passphrase", pin: pins.next) == .wrongPassphrase)
        #expect(model.stage == .onboarding)
        #expect(await model.checkBackup(copy, passphrase: passphrase) == nil)
        #expect(await model.restore(copy, passphrase: passphrase, pin: pins.next) == nil)
        #expect(model.stage == .unlocked)
        #expect(model.snapshot.identity == identity && identity != nil)
        #expect(model.snapshot.chats.first?.preview?.text == "kept")
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(await model.restore(elsewhere, passphrase: passphrase, pin: pins.next) != nil)
    }

    @Test func aRemovedDuressPinIsAWrongPin() async {
        let model = await unlockedModel()
        #expect(await model.setDuressPin(pins.duress, current: pins.current) == .done)
        await model.clearDuressPin()
        #expect(!model.snapshot.hasDuressPin)
        model.lockNow()
        await settle(model)
        await model.unlock(pin: pins.duress)
        #expect(model.stage == .locked)
        #expect(model.unlockMessage == .wrongPin)
    }

    @Test func theAppHasNoCameraScan() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") == nil)
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSFaceIDUsageDescription") != nil)
    }

    @Test func unlockingRightAfterLockingWaitsForTheLock() async {
        let model = await unlockedModel()
        for _ in 0..<5 {
            model.lockNow()
            await model.unlock(pin: pins.current)
            #expect(model.stage == .unlocked)
            #expect(await model.perform { try await $0.snapshot() } != nil)
        }
    }

    @Test func theIdentityShowsAStadeIDAndAFingerprint() async throws {
        let model = await unlockedModel()
        let identity = try #require(model.snapshot.identity)
        #expect(identity.stadeID.range(of: "^STADE(-[0-9A-Z]{4}){3}$", options: .regularExpression) != nil)
        #expect(!identity.fingerprint.isEmpty)
        #expect(identity.signingKey.count == 32)
    }

    @Test func avatarColoursFollowTheOriginalRule() {
        #expect(AvatarTone.index(name: "", key: Data([0])) == 0)
        #expect(AvatarTone.index(name: "", key: Data([1, 2])) == (31 + 2) % 8)
        #expect(AvatarTone.index(name: "", key: Data([0xff])) == 0x7fff_ffff % 8)
        #expect(AvatarTone.index(name: "D", key: Data()) == 68 % 8)
        #expect(AvatarTone.index(name: "", key: Data(repeating: 0x7f, count: 32)) == Self.reference(Array(repeating: 0x7f, count: 32)))
    }

    private static func reference(_ bytes: [Int64]) -> Int {
        Int(bytes.reduce(0) { ($0 * 31 + $1) & 0x7fff_ffff } % 8)
    }

    @Test func theSafetyNumberIsShownInFourRowsOfFives() {
        let digits = String(repeating: "0123456789", count: 6)
        let rows = ContactScreen.rows(of: digits)
        #expect(rows.count == 4)
        #expect(rows.allSatisfy { $0.split(separator: " ").count == 3 })
        #expect(rows.joined().filter(\.isNumber) == digits)
    }

    @Test func aRemovedContactLeavesNoOpenScreen() async throws {
        let model = await unlockedModel()
        _ = await model.accept(try syntheticInvitation(), alias: "")
        let id = try #require(model.snapshot.chats.first?.id)
        model.open(.chat(id))
        model.open(.profile(id))
        await model.remove(id)
        #expect(model.path.isEmpty)
        #expect(model.snapshot.chats.isEmpty)
    }

    @Test func aWrongPinIsNoticedBeforeANewOneIsChosen() async {
        let model = await unlockedModel()
        #expect(await model.confirm(pin: pins.wrong) == .wrongPin)
        #expect(await model.confirm(pin: pins.current) == .done)
        model.lockNow()
        #expect(await model.confirm(pin: pins.current) == .failed)
    }

    @Test func aSharedInvitationIsAFileThatIsRemovedAgain() async throws {
        let model = await unlockedModel()
        let code = await model.makeInvitation()
        let file = try #require(await model.shareInvitation(code))
        #expect(file.lastPathComponent == "invite.stadeid")
        #expect(try Data(contentsOf: file) == Data(code.utf8))
        model.forgetBackups()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}

@MainActor
@Suite("Navigation and events")
struct NavigationTests {
    @Test func everyReaderGetsEveryEventUntilItStops() async {
        let hub = EventHub<Int>()
        var first = hub.subscribe().makeAsyncIterator(), second = hub.subscribe().makeAsyncIterator()
        hub.send(1)
        hub.send(2)
        #expect(await first.next() == 1)
        #expect(await first.next() == 2)
        #expect(await second.next() == 1)
        #expect(await second.next() == 2)
    }

    @Test func nothingOffersAScreenThatIsNotThereYet() {
        #expect(HomeCreation.available.allSatisfy { $0.route?.hasScreen != false })
        #expect(HomeDestination.visible == [.chats, .add, .radar])
        for route in [Route.createGroup, .createStadium, .joinStadium, .group("a"), .stadium("a")] { #expect(!route.hasScreen) }
        for route in [Route.radar, .stadey, .starred, .archiveSettings] { #expect(route.hasScreen) }
        #expect(Route.chat("a", message: "b").conversation == "a")
        #expect(Route.group("a").conversation == "a")
    }

    @Test func everyIconHasItsPicture() {
        let creations: [HomeCreation] = [.contact, .group, .stadium, .joinStadium]
        let icons = StadeIcon.all + creations.map(\.icon) + [HomeDestination.chats, .add, .radar].map(\.icon)
        for icon in icons { #expect(icon.hasPicture, "\(icon)") }
    }
}

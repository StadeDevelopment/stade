import Combine
import Foundation
import Observation
import StadeCrypto
import StadeKit
import StadeSecurity
import StadeStorage
import StadeUI
import UIKit

@MainActor
@Observable
final class AppModel {
    enum Stage: Equatable {
        case loading
        case onboarding
        case locked
        case unlocked
        case unreadable
        case unavailable
    }

    enum UnlockMessage: Equatable {
        case wrongPin
        case biometricInvalidated
        case failed
    }

    enum PinChange: Equatable {
        case done
        case cancelled
        case wrongPin
        case pinsMustDiffer
        case failed
    }

    enum Accepted: Equatable {
        case added(String)
        case updated(String)
        case refused(AcceptFailure)
        case differentKeys
        case failed
    }

    enum LocalNetwork: Equatable {
        case off
        case starting
        case ready([LocalAddress])
        case failed
    }

    enum ConnectionOutcome: Equatable {
        case connected
        case invalidAddress
        case unreachable
        case permissionDenied
        case differentPerson
        case refused
        case versionMismatch
        case failed
    }

    enum BackupExport: Equatable {
        case ready(URL)
        case wrongPin
        case refused(String)
        case cancelled
        case failed
    }

    enum PendingInvitation: Equatable {
        case code(String)
        case invalid
    }

    static let clipboardSeconds: TimeInterval = 60
    private static let phoneLockWait = Duration.seconds(20)

    private(set) var stage = Stage.loading
    private(set) var snapshot = SessionSnapshot()
    private(set) var attributes = [String: ChatAttributes]()
    private(set) var profile = ChatPreferences()
    private(set) var localNetwork = LocalNetwork.off
    private(set) var onionState = OnionState.off
    private(set) var onionAddress: String?
    private(set) var revision = 0
    private(set) var busy = false
    private(set) var unlockMessage: UnlockMessage?
    private(set) var attemptsLeft = 0
    private(set) var lockoutUntil: Date?
    private(set) var suggestsBiometrics = false
    private(set) var biometricsEnabled = false
    var restoredWithoutOnion = false
    private(set) var copies = 0
    private(set) var pendingInvitation: PendingInvitation?
    var showsFailure = false
    var tab = HomeDestination.chats
    private(set) var creation = HomeCreation.contact
    var card: HomeCreation?
    var path = [Route]() {
        didSet { if path.last?.conversation != oldValue.last?.conversation { events.send(.opened(path.last?.conversation)) } }
    }

    var language: AppLocale {
        didSet {
            preferences.language = language
            strings = StadeTexts(language)
        }
    }
    var theme: AppTheme { didSet { preferences.theme = theme } }
    private(set) var strings: StadeTexts

    let dials = DialLog()
    @ObservationIgnored let events = EventHub<AppEvent>()
    @ObservationIgnored let notifier: MessageNotifier?
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let clipboard: Clipboard
    @ObservationIgnored private(set) var link: OnionLink?
    @ObservationIgnored private var refreshes = 0
    @ObservationIgnored private var shownRefresh = 0
    @ObservationIgnored let shield: PrivacyShield
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let biometrics: any BiometricVault
    @ObservationIgnored private let deviceSecret: any DeviceSecretStore
    @ObservationIgnored private let network: any Transport
    @ObservationIgnored private var phoneLock: AnyCancellable?
    @ObservationIgnored private let onion: (any OnionNetwork)?
    @ObservationIgnored private let backups = BackupFiles()
    @ObservationIgnored private let directory: @Sendable () throws -> URL
    @ObservationIgnored private(set) var session: StadeSession?
    @ObservationIgnored private var appLock: AppLock
    @ObservationIgnored private var started = false
    @ObservationIgnored private var finishesWipe = true
    @ObservationIgnored private var afterLeaving: Task<Void, Never>?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var changes: Task<Void, Never>?
    @ObservationIgnored private var locking: Task<Void, Never>?
    @ObservationIgnored private var commits = [UUID: Task<Void, Never>]()
    @ObservationIgnored let composers = NSHashTable<ConversationTools>.weakObjects()
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private let pause: LocalDialer.Pause
    @ObservationIgnored private(set) lazy var localDialer = LocalDialer(pause: pause) { [weak self] in
        await self?.dialLocally($0) ?? .nothingToDial
    }
    @ObservationIgnored private var teardown: Task<Void, Never>?
    @ObservationIgnored private var linking: Task<Void, Never>?
    @ObservationIgnored private var onionChange: Task<Void, Never>?

    init(
        directory: @escaping @Sendable () throws -> URL = { try ProtectedDirectory.applicationSupport(named: "Stade").url },
        deviceSecret: (any DeviceSecretStore)? = nil,
        biometrics: (any BiometricVault)? = nil,
        network: any Transport = LocalTransport(),
        onion: (any OnionNetwork)? = nil,
        defaults: UserDefaults = .standard,
        notifier: MessageNotifier? = nil,
        clipboard: Clipboard = .shared,
        clock: LockClock = .system,
        pause: @escaping LocalDialer.Pause = { try await Task.sleep(for: $0) }
    ) {
        self.pause = pause
        self.defaults = defaults
        self.notifier = notifier
        self.clipboard = clipboard
        self.directory = directory
        self.deviceSecret = deviceSecret ?? KeychainDeviceSecretStore(namespace: Self.keychain)
        self.biometrics = biometrics ?? KeychainBiometricVault(namespace: Self.keychain, account: "data-key")
        self.network = network
        self.onion = onion
        preferences = Preferences(defaults: defaults)
        language = preferences.language
        theme = preferences.theme
        strings = StadeTexts(preferences.language)
        appLock = AppLock(timeout: .immediately, clock: clock)
        shield = PrivacyShield { StadePrivacyCover(mark: .stade) }
        phoneLock = NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.phoneLocks() } }
    }

    static var keychain: KeychainNamespace {
        guard let identifier = Bundle.main.bundleIdentifier,
              let group = Bundle.main.object(forInfoDictionaryKey: "StadeKeychainGroup") as? String,
              let namespace = try? KeychainNamespace(product: identifier, accessGroup: group)
        else { fatalError("StadeKeychainGroup does not belong to this app") }
        return namespace
    }

    var isUnlocked: Bool { stage == .unlocked }

    var chatPath: [String] {
        get { path.compactMap { if case .chat(let id, _) = $0 { id } else { nil } } }
        set { path = newValue.map { .chat($0) } }
    }

    func open(_ route: Route) {
        guard isUnlocked, path.last != route else { return }
        path.append(route)
    }

    func show(_ route: Route?) {
        guard isUnlocked else { return }
        card = nil
        tab = .chats
        path = route.map { [$0] } ?? []
    }

    func create(_ creation: HomeCreation) {
        guard isUnlocked else { return }
        self.creation = creation
        path = []
        tab = .add
    }

    func back() { if !path.isEmpty { path.removeLast() } }

    func start() async {
        guard !started else { return }
        started = true
        while !UIApplication.shared.isProtectedDataAvailable {
            for await _ in NotificationCenter.default
                .notifications(named: UIApplication.protectedDataDidBecomeAvailableNotification).map({ _ in () }) { break }
        }
        await open()
    }

    func open() async {
        stage = .loading
        backups.clear()
        MediaFiles.clear()
        NotificationPicture.clear()
        if session == nil {
            let directory = directory, deviceSecret = deviceSecret
            session = await Task.detached { try? StadeSession(directory: directory(), deviceSecret: deviceSecret) }.value
            watchForChanges()
        }
        guard let session else {
            stage = .unavailable
            return
        }
        if finishesWipe, PlatformPreferences(defaults: defaults).isWiping { _ = await erase(session) }
        switch await session.presence {
        case .absent:
            _ = biometrics.clear()
            biometricsEnabled = false
            lockoutUntil = nil
            unlockMessage = nil
            stage = .onboarding
        case .unreadable:
            stage = .unreadable
        case .present:
            await showLockScreen(suggestingBiometrics: true)
        }
    }

    func create(pin: String, nickname: String) async {
        guard let session, stage == .onboarding, !busy, let ticket = appLock.beginUnlock() else { return }
        busy = true
        defer { busy = false }
        PlatformPreferences(defaults: defaults).isWiping = false
        do {
            try await session.create(pin: pin, nickname: nickname)
            guard appLock.finishUnlock(ticket, succeeded: true) else {
                await session.lock()
                await showLockScreen(suggestingBiometrics: false)
                return
            }
            await enter()
        } catch {
            _ = appLock.finishUnlock(ticket, succeeded: false)
            showsFailure = true
        }
    }

    func unlock(pin: String) async {
        await attempt({ try await $0.unlock(pin: pin) }, wrong: { .wrongPin })
    }

    func unlockWithBiometrics() async {
        guard stage == .locked, !busy, canUseBiometrics, (lockoutUntil ?? .distantPast) <= .now else { return }
        suggestsBiometrics = false
        busy = true
        let outcome = await shield.suspended { await biometrics.retrieve(reason: strings(.biometricUnlockReason)) }
        busy = false
        switch outcome {
        case .success(let dataKey):
            defer { dataKey.erase() }
            await attempt({ try await $0.unlock(dataKey: dataKey) }, wrong: { [weak self] in
                self?.disableBiometrics()
                return .biometricInvalidated
            })
        case .invalidated:
            disableBiometrics()
            unlockMessage = .biometricInvalidated
        case .cancelled, .failed, .unavailable:
            break
        }
    }

    var biometricAvailability: BiometricAvailability { biometrics.availability() }

    var canUseBiometrics: Bool {
        guard biometricsEnabled, case .ready = biometrics.availability() else { return false }
        return true
    }

    var gateBiometrics: GateBiometrics? {
        guard canUseBiometrics else { return nil }
        let available = biometrics.availability()
        return GateBiometrics(title: strings(.unlockWith, available.name), symbol: available.symbol) { [weak self] in
            await self?.confirmWithBiometrics() ?? .cancelled
        }
    }

    func confirmWithBiometrics() async -> GateBiometrics.Answer {
        await withBiometrics { try await $0.confirm(dataKey: $1) }
    }

    private func withBiometrics(_ use: (StadeSession, SecretBytes) async throws -> Bool) async -> GateBiometrics.Answer {
        guard let session, isUnlocked, canUseBiometrics else { return .cancelled }
        let name = biometrics.availability().name
        switch await shield.suspended({ await biometrics.retrieve(reason: strings(.biometricUnlockReason)) }) {
        case .success(let dataKey):
            defer { dataKey.erase() }
            guard let isRight = try? await use(session, dataKey), isUnlocked else { return .cancelled }
            if isRight { return .confirmed }
        case .invalidated: break
        case .cancelled, .failed, .unavailable: return .cancelled
        }
        disableBiometrics()
        return .refused(strings(.biometricInvalidated, name))
    }

    func enableBiometrics(pin: String) async -> PinChange {
        guard let session, isUnlocked else { return .failed }
        guard let confirmed = try? await session.confirm(pin: pin) else { return .failed }
        guard let dataKey = confirmed.dataKey else { return refused(confirmed.outcome) }
        defer { dataKey.erase() }
        let enrollment = await shield.suspended {
            await biometrics.enroll(dataKey, reason: strings(.biometricEnrollSubtitle))
        }
        biometricsEnabled = biometrics.holdsSecret()
        return switch enrollment {
        case .enrolled: .done
        case .cancelled: .cancelled
        case .unavailable, .failed: .failed
        }
    }

    func confirm(pin: String) async -> PinChange {
        guard let session, isUnlocked, let confirmed = try? await session.confirm(pin: pin) else { return .failed }
        confirmed.dataKey?.erase()
        return confirmed.outcome == .success ? .done : refused(confirmed.outcome)
    }

    func disableBiometrics() {
        _ = biometrics.clear()
        biometricsEnabled = biometrics.holdsSecret()
    }

    func changePin(current: String, new: String) async -> PinChange {
        guard let session, isUnlocked else { return .failed }
        do {
            let outcome = try await session.changePin(current: current, new: new)
            return outcome == .success ? .done : refused(outcome)
        } catch {
            return error as? VaultFailure == .pinsMustDiffer ? .pinsMustDiffer : .failed
        }
    }

    func setDuressPin(_ pin: String, current: String) async -> PinChange {
        guard let session, isUnlocked else { return .failed }
        do {
            let outcome = try await session.setDuressPin(pin, current: current)
            await refresh()
            return outcome == .success ? .done : refused(outcome)
        } catch {
            return error as? VaultFailure == .pinsMustDiffer ? .pinsMustDiffer : .failed
        }
    }

    func exportBackup(passphrase: String, pin: String) async -> BackupExport {
        guard let session, isUnlocked else { return .failed }
        do {
            let file = try backups.newFile(named: Self.backupName)
            let outcome = try await session.exportBackup(to: file, passphrase: passphrase, pin: pin)
            guard isUnlocked else {
                backups.clear()
                return .failed
            }
            guard outcome == .success else {
                _ = refused(outcome)
                return .wrongPin
            }
            return .ready(file)
        } catch {
            return .failed
        }
    }

    func exportBackupWithBiometrics(passphrase: String) async -> BackupExport {
        guard let file = try? backups.newFile(named: Self.backupName) else { return .failed }
        var failed = false
        let answer = await withBiometrics { session, dataKey in
            do {
                return try await session.exportBackup(to: file, passphrase: passphrase, dataKey: dataKey)
            } catch {
                failed = true
                throw error
            }
        }
        if answer == .confirmed { return .ready(file) }
        backups.clear()
        if case .refused(let reason) = answer { return .refused(reason) }
        return failed ? .failed : .cancelled
    }

    private static var backupName: String { "Stade-" + Date().formatted(.iso8601.year().month().day()) }

    func forgetBackups() { backups.clear() }

    func importBackup(_ source: URL) async -> URL? {
        let backups = backups
        return await Task.detached { try? backups.copy(source) }.value
    }

    func checkBackup(_ file: URL, passphrase: String) async -> BackupFailure? {
        busy = true
        defer { busy = false }
        return await Task.detached {
            do {
                try BackupFile.check(file, passphrase: passphrase)
                return nil
            } catch {
                return error as? BackupFailure ?? .damaged
            }
        }.value
    }

    func restore(_ file: URL, passphrase: String, pin: String) async -> BackupFailure? {
        guard let session, stage == .onboarding, !busy, let ticket = appLock.beginUnlock() else { return .damaged }
        busy = true
        defer { busy = false }
        PlatformPreferences(defaults: defaults).isWiping = false
        do {
            try await session.restoreBackup(from: file, passphrase: passphrase, pin: pin)
            backups.clear()
            guard appLock.finishUnlock(ticket, succeeded: true) else {
                await session.lock()
                await showLockScreen(suggestingBiometrics: false)
                return nil
            }
            restoredWithoutOnion = (try? await session.backupContents().hasOnionAddress) == false
            await enter()
            return nil
        } catch {
            _ = appLock.finishUnlock(ticket, succeeded: false)
            return error as? BackupFailure ?? .damaged
        }
    }

    func clearDuressPin() async { await perform { try await $0.clearDuressPin() } }

    func lockNow() { lock(suggestingBiometrics: false) }

    func enterBackground() {
        if appLock.enterBackground() == .lock { lock(suggestingBiometrics: true) } else {
            stopLocalNetwork()
            suspendOnion()
            waitForThePhoneToLock()
        }
    }

    func phoneLocks() {
        guard isUnlocked, snapshot.settings.platform.locksWithPhone else { return }
        lock(suggestingBiometrics: true)
    }

    private func waitForThePhoneToLock() {
        guard isUnlocked, snapshot.settings.platform.locksWithPhone else { return }
        let task = UIApplication.shared.beginBackgroundTask { [weak self] in self?.afterLeaving?.cancel() }
        afterLeaving = Task {
            try? await Task.sleep(for: Self.phoneLockWait)
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    func enterForeground() {
        afterLeaving?.cancel()
        if appLock.enterForeground() == .lock { lock(suggestingBiometrics: true) } else {
            startLocalNetwork()
            changeOnion { await $0.resume() }
        }
    }

    func copy(_ value: String) {
        clipboard.copy(value, expiresAfter: Self.clipboardSeconds)
        copies += 1
    }

    func receive(invitation code: String) { pendingInvitation = .code(code) }

    func receive(_ url: URL) {
        guard url.isFileURL else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        pendingInvitation = InvitationFile.read(url).map(PendingInvitation.code) ?? .invalid
    }

    func takePendingInvitation() -> PendingInvitation? {
        defer { pendingInvitation = nil }
        return pendingInvitation
    }

    func accept(_ code: String, alias: String) async -> Accepted {
        guard let session, isUnlocked else { return .failed }
        do {
            let acceptance = try await session.accept(code, alias: alias)
            await refresh()
            if !acceptance.isNew { localDialer.restart(acceptance.contactID) }
            let name = snapshot.chats.first { $0.id == acceptance.contactID }?.nickname ?? ""
            return acceptance.isNew ? .added(name) : .updated(name)
        } catch let failure as AcceptFailure {
            return .refused(failure)
        } catch ProtocolFailure.identityMismatch {
            return .differentKeys
        } catch {
            return .failed
        }
    }

    var localAddresses: [LocalAddress] {
        if case .ready(let addresses) = localNetwork { addresses } else { [] }
    }

    func shareInvitation(_ code: String) async -> URL? {
        let backups = backups
        return await Task.detached { try? backups.newInvitation(code) }.value
    }

    var ownAddresses: [String] { localAddresses.map(\.text) + [onionAddress].compactMap { $0 } }

    func makeInvitation() async -> String {
        let addresses = ownAddresses
        return await perform { try await $0.invitation(addresses: addresses) } ?? ""
    }

    func allowTor(_ allowed: Bool) async {
        await perform { try await $0.update { $0.platform.torEnabled = allowed } }
        if allowed { await startOnion() } else {
            stopOnion()
            await session?.disconnectOnion()
        }
    }

    func allowLocalConnections(_ allowed: Bool) async {
        await perform { try await $0.update { $0.allowsLocalConnections = allowed } }
        if allowed { startLocalNetwork() } else { stopLocalNetwork() }
    }

    func connect(to address: String, contactID: String) async -> ConnectionOutcome {
        guard let session, isUnlocked, case .ready = localNetwork else { return .failed }
        let own = ownAddresses
        do {
            guard let expected = try await session.expectedPeer(contactID) else { return .failed }
            note(DialAttempt(address: address, status: .trying), for: contactID)
            defer { dials.settle(address, for: contactID) }
            let connection = try await network.connect(to: address)
            note(DialAttempt(address: address, status: .verifying), for: contactID)
            let (connected, feed) = AsyncThrowingStream.makeStream(of: Void.self)
            Task {
                do {
                    try await session.serve(connection, outbound: true, expecting: expected, addresses: own) { feed.yield() }
                    feed.finish()
                } catch {
                    feed.finish(throwing: error)
                }
            }
            for try await _ in connected {
                note(DialAttempt(address: address, status: .connected), for: contactID)
                await refresh()
                return .connected
            }
            if Task.isCancelled { await connection.close() }
            return await outcomeWithoutLink(contactID)
        } catch let failure as TransportFailure {
            return switch failure {
            case .invalidAddress: .invalidAddress
            case .permissionDenied: .permissionDenied
            case .unreachable, .noFreePort: .unreachable
            }
        } catch ProtocolFailure.identityMismatch {
            return .differentPerson
        } catch ProtocolFailure.versionMismatch {
            return .versionMismatch
        } catch {
            return await outcomeWithoutLink(contactID)
        }
    }

    private func outcomeWithoutLink(_ contactID: String) async -> ConnectionOutcome {
        await refresh()
        return snapshot.chats.contains { $0.id == contactID && $0.isConnected } ? .connected : .refused
    }

    func send(
        _ text: String, with image: MessageImage? = nil, to contactID: String, replyingTo target: String? = nil
    ) async -> MessageFailure? {
        guard let session, isUnlocked else { return nil }
        do {
            if let image {
                try await session.send(image, caption: text, to: contactID, replyingTo: target)
            } else {
                try await session.send(text, to: contactID, replyingTo: target)
            }
            await refresh()
            return nil
        } catch let failure as MessageFailure {
            return failure
        } catch {
            if appLock.phase == .unlocked { showsFailure = true }
            return .empty
        }
    }

    @discardableResult
    func perform<Value: Sendable>(_ operation: @Sendable (StadeSession) async throws -> Value) async -> Value? {
        guard let session, appLock.phase == .unlocked else { return nil }
        do {
            let value = try await operation(session)
            await refresh()
            return appLock.phase == .unlocked ? value : nil
        } catch is CancellationError {
            return nil
        } catch {
            if appLock.phase == .unlocked { showsFailure = true }
            return nil
        }
    }

    func commit(
        _ operation: @escaping @Sendable (StadeSession) async throws -> Void, then finish: @escaping @MainActor ((any Error)?) -> Void
    ) async {
        guard let session, appLock.phase == .unlocked else { return finish(MessageFailure.unknownContact) }
        let id = UUID(), background = UIApplication.shared.beginBackgroundTask()
        let work = Task {
            var failure: (any Error)?
            do { try await operation(session) } catch { failure = error }
            finish(failure)
            commits[id] = nil
            UIApplication.shared.endBackgroundTask(background)
        }
        commits[id] = work
        await work.value
        await refresh()
    }

    func remove(_ contactID: String) async {
        guard await perform({ try await $0.removeContact(contactID) }) != nil else { return }
        path.removeAll { $0.conversation == contactID }
    }

    func wipe() async { await wipe(reportingFailure: true) }

    private func wipe(reportingFailure: Bool) async {
        guard let session, stage == .locked || stage == .unlocked || stage == .unreadable else { return }
        stage = .loading
        appLock.lock()
        watcher?.cancel()
        stopLocalNetwork()
        clearVisibleData()
        pendingInvitation = nil
        let succeeded = await erase(session)
        events.send(.wiped)
        await open()
        if !succeeded, reportingFailure { showsFailure = true }
    }

    private func erase(_ session: StadeSession) async -> Bool {
        let task = UIApplication.shared.beginBackgroundTask()
        defer { UIApplication.shared.endBackgroundTask(task) }
        let preferences = PlatformPreferences(defaults: defaults)
        preferences.isWiping = true
        finishesWipe = false
        forgetSystemTraces()
        _ = biometrics.clear()
        stopOnion(erasing: true)
        guard await session.wipe() else { return false }
        Task { [onionChange] in
            await onionChange?.value
            preferences.isWiping = false
        }
        return true
    }

    private func refused(_ outcome: UnlockOutcome) -> PinChange {
        if case .lockedOut = outcome { lock(suggestingBiometrics: false) }
        return .wrongPin
    }

    private func refresh() async {
        refreshes += 1
        let number = refreshes
        guard let session, let snapshot = try? await session.snapshot() else { return }
        let details = try? await session.chatDetails()
        guard appLock.phase == .unlocked, number > shownRefresh else { return }
        shownRefresh = number
        self.snapshot = snapshot
        if let details { apply(details) }
        localDialer.follow(
            waiting: Set(snapshot.chats.filter { !$0.isConnected }.map(\.id)), connected: Set(snapshot.chats.filter(\.isConnected).map(\.id))
        )
        appLock.timeout = snapshot.settings.timeout
        await notify()
    }

    private func apply(_ details: ChatDetails) {
        if attributes != details.attributes { attributes = details.attributes }
        if profile != details.profile { profile = details.profile }
    }

    private func enter() async {
        await refresh()
        guard appLock.phase == .unlocked else { return }
        lockoutUntil = nil
        biometricsEnabled = biometrics.holdsSecret()
        stage = .unlocked
        events.send(.unlocked)
        Task { await notifier?.unlocked(snapshot.settings.platform) }
        watchForIdle()
        startLocalNetwork()
        await startOnion()
    }

    func startOnion() async {
        guard let session, let onion, isUnlocked, snapshot.settings.platform.torEnabled, linking == nil else { return }
        let address = try? await session.onionAddress().text
        guard isUnlocked, linking == nil else { return }
        onionAddress = address
        let link = OnionLink(session: session, network: onion)
        self.link = link
        linking = Task { [weak self, onionChange] in
            await onionChange?.value
            guard !Task.isCancelled else { return }
            await link.run { [weak self] contact, attempt in
                await self?.note(attempt, for: contact)
            } onState: { [weak self] state in await self?.show(state) }
        }
    }

    private func show(_ state: OnionState) {
        if linking != nil { onionState = state }
    }

    private func suspendOnion() {
        changeOnion { [session] in
            await $0.suspend()
            await session?.disconnect()
        }
    }

    func stopOnion(erasing: Bool = false) {
        let running = linking
        linking = nil
        link = nil
        running?.cancel()
        onionState = .off
        onionAddress = nil
        guard running != nil || erasing else { return }
        changeOnion(evenLocked: true) {
            await $0.stop()
            await running?.value
            if erasing { await $0.erase() } else { await $0.stop() }
        }
    }

    private func changeOnion(evenLocked: Bool = false, _ change: @escaping @Sendable (any OnionNetwork) async -> Void) {
        guard let onion, evenLocked || linking != nil else { return }
        let background = UIApplication.shared.beginBackgroundTask()
        let previous = onionChange
        onionChange = Task {
            await previous?.value
            await change(onion)
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    private func startLocalNetwork() {
        guard let session, isUnlocked, snapshot.settings.allowsLocalConnections, listening == nil else { return }
        localNetwork = .starting
        listening = Task { [weak self, network, teardown] in
            await teardown?.value
            do {
                let incoming = try await network.start()
                let addresses = await network.addresses()
                guard !Task.isCancelled else { return }
                self?.localNetwork = .ready(addresses.compactMap(LocalAddress.init))
                self?.followLocalNetwork()
                for await connection in incoming {
                    let own = self?.ownAddresses ?? []
                    Task { try? await session.serve(connection, outbound: false, addresses: own) }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.localNetwork = .failed
            }
        }
    }

    private func followLocalNetwork() {
        following = Task { [weak self, network] in
            var last = [String]()
            for await hosts in await network.hosts() where hosts != last {
                guard !Task.isCancelled else { return }
                last = hosts
                if hosts.isEmpty { self?.localDialer.stop() } else { self?.localDialer.start() }
            }
        }
    }

    private func stopLocalNetwork() {
        following?.cancel()
        following = nil
        localDialer.stop()
        guard let running = listening else { return }
        listening = nil
        localNetwork = .off
        running.cancel()
        teardown = Task { [network, session] in
            await network.stop()
            await running.value
            await network.stop()
            await session?.disconnect(localOnly: true)
        }
    }

    private func watchForChanges() {
        guard let session else { return }
        followRooms(session)
        changes = Task { [weak self] in
            for await _ in session.changes {
                await self?.refresh()
                self?.revision += 1
                self?.events.send(.changed)
            }
        }
    }

    private func attempt(
        _ operation: (StadeSession) async throws -> UnlockOutcome,
        wrong: () -> UnlockMessage
    ) async {
        guard let session, stage == .locked, !busy, let ticket = appLock.beginUnlock() else { return }
        busy = true
        unlockMessage = nil
        defer { busy = false }
        await locking?.value
        let outcome = try? await operation(session)
        let accepted = appLock.finishUnlock(ticket, succeeded: outcome == .success)
        switch outcome {
        case .success:
            guard accepted else {
                await session.lock()
                return
            }
            await enter()
        case .duress: await wipe(reportingFailure: false)
        case .wrong:
            attemptsLeft = await session.attemptsBeforeLockout
            unlockMessage = wrong()
        case .lockedOut(let until): lockoutUntil = Date(timeIntervalSince1970: Double(until) / 1000)
        case nil: unlockMessage = .failed
        }
    }

    private func clearVisibleData() {
        restoredWithoutOnion = false
        snapshot = SessionSnapshot()
        apply(ChatDetails())
        path = []
        card = nil
        creation = .contact
        tab = .chats
        dials.clear()
        localDialer.follow(waiting: [], connected: [])
        showsFailure = false
        backups.clear()
        MediaFiles.clear()
    }

    private func lock(suggestingBiometrics: Bool) {
        appLock.lock()
        afterLeaving?.cancel()
        watcher?.cancel()
        stopLocalNetwork()
        stopOnion()
        clearVisibleData()
        NotificationPicture.clear()
        guard let session else { return }
        let task = UIApplication.shared.beginBackgroundTask()
        let wasUnlocked = stage == .unlocked
        if wasUnlocked {
            stage = .locked
            events.send(.locked)
            notifier?.locked()
        }
        let unfinished = Array(commits.values), open = composers.allObjects
        locking = Task {
            for commit in unfinished { await commit.value }
            for draft in open.compactMap({ $0.takeUnsavedDraft() }) { try? await session.saveDraft(draft.text, in: draft.room) }
            await session.lock()
            UIApplication.shared.endBackgroundTask(task)
            if wasUnlocked { await showLockScreen(suggestingBiometrics: suggestingBiometrics) }
        }
    }

    private func showLockScreen(suggestingBiometrics: Bool) async {
        guard let session else { return }
        let until = await session.lockedUntil
        guard appLock.phase != .unlocked else { return }
        lockoutUntil = until > 0 ? Date(timeIntervalSince1970: Double(until) / 1000) : nil
        unlockMessage = nil
        biometricsEnabled = biometrics.holdsSecret()
        suggestsBiometrics = suggestingBiometrics && canUseBiometrics
        stage = .locked
    }

    private func watchForIdle() {
        watcher?.cancel()
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                if !self.appLock.isForeground, self.appLock.evaluate() == .lock { self.lock(suggestingBiometrics: false) }
            }
        }
    }
}

extension SessionSettings {
    var timeout: AutoLockTimeout {
        switch autoLockSeconds {
        case 0: .immediately
        case ..<0: .never
        default: .after(seconds: autoLockSeconds)
        }
    }
}

import StadeKit
import StadeUI
import SwiftUI

struct OnboardingScreen: View {
    private enum Step: Hashable {
        case nickname
        case pin
        case confirmation(String)
        case passphrase(URL)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var backup: OpenedBackup?
    @State private var importsBackup = false
    @State private var restoreError: BackupFailure?
    @State private var step = Step.nickname
    @State private var nickname = ""
    @State private var mismatch = false
    @State private var attempt = 0

    var body: some View {
        switch step {
        case .nickname: welcome
        case .passphrase(let file):
            RestorePassphraseScreen(file: file) { opened in
                backup = opened
                step = .pin
            } onFailure: { failure in
                restoreError = failure
                leaveRestore()
            }
        case .pin:
            PinPrompt(
                title: model.strings(.newPinTitle),
                message: model.strings(.newPinSubtitle, PinPolicy.minimumLength, PinPolicy.maximumLength),
                tip: model.strings(.pinTip), cancel: back(leaveRestore), onEdit: {}, onSubmit: { step = .confirmation($0) }
            ) { EmptyView() }
                .id(step)
        case .confirmation(let first):
            PinPrompt(
                title: model.strings(.confirmPinTitle), message: model.strings(.confirmPinSubtitle),
                error: mismatch ? model.strings(.pinMismatch) : nil, attempt: attempt, isBusy: model.busy, expected: first.count,
                cancel: back { step = .pin }, onEdit: { mismatch = false }
            ) { second in
                guard first == second else {
                    mismatch = true
                    attempt += 1
                    return
                }
                finish(first)
            } extra: { EmptyView() }
                .id(step)
        }
    }

    private var welcome: some View {
        EntryScreen {
            BrandMark(size: 96).padding(.bottom, 20)
            Text(model.strings(.welcomeTitle)).typography(.titleLarge).accessibilityAddTraits(.isHeader)
            Text(model.strings(.welcomeBody))
                .typography(.bodyMedium)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .padding(.top, 8)
                .padding(.bottom, 28)
            VStack(spacing: 0) {
                OutlinedField(title: model.strings(.nickname), text: $nickname, identifier: "nickname", capitalization: .words)
                    .multilineTextAlignment(.leading)
                Button(model.strings(.next)) { step = .pin }
                    .buttonStyle(.action(fills: true))
                    .disabled(DisplayName.sanitize(nickname).isEmpty)
                    .padding(.top, 16)
                    .accessibilityIdentifier("continue")
                Button(model.strings(.restoreTitle)) { importsBackup = true }
                    .buttonStyle(.action(.text))
                    .padding(.top, 10)
                    .accessibilityIdentifier("restore")
                if let restoreError { ErrorText(text: model.strings(restoreError.text)).padding(.top, 8) }
            }
            .frame(minWidth: 280, maxWidth: 420)
        }
        .fileImporter(isPresented: $importsBackup, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else { return }
            Task {
                restoreError = nil
                if let file = await model.importBackup(url) { step = .passphrase(file) } else { restoreError = .notABackup }
            }
        }
    }

    private func finish(_ pin: String) {
        Task {
            guard let backup else { return await model.create(pin: pin, nickname: nickname) }
            restoreError = await model.restore(backup.file, passphrase: backup.passphrase, pin: pin)
            if restoreError != nil { leaveRestore() }
        }
    }

    private func leaveRestore() {
        backup = nil
        model.forgetBackups()
        step = .nickname
    }

    private func back(_ action: @escaping () -> Void) -> Keypad.Cancel {
        Keypad.Cancel(title: model.strings(.back), identifier: "back", action: action)
    }
}

struct LockScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var attempt = 0
    @State private var hidesError = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            prompt(remaining: Int((model.lockoutUntil?.timeIntervalSince(timeline.date) ?? 0).rounded(.up)))
        }
        .task(id: scenePhase) {
            if scenePhase == .active, model.suggestsBiometrics { await model.unlockWithBiometrics() }
        }
    }

    private func prompt(remaining: Int) -> some View {
        PinPrompt(
            title: nil, message: model.strings(remaining > 0 ? .tooManyAttempts : .unlockSubtitle),
            error: remaining > 0 ? model.strings(.retryIn, model.strings.remaining(remaining)) : hidesError ? nil : model.unlockMessage.map(text),
            attempt: attempt, isBusy: model.busy, isBlocked: remaining > 0, isScrambled: PlatformPreferences(defaults: model.defaults).scramblesKeypad,
            onEdit: { hidesError = true }
        ) { entered in
            Task {
                await model.unlock(pin: entered)
                hidesError = false
                if model.stage == .locked { attempt += 1 }
            }
        } extra: {
            VStack(spacing: 4) {
                if model.canUseBiometrics {
                    Button { Task { await model.unlockWithBiometrics() } } label: {
                        Label {
                            Text(model.strings(.unlockWith, model.biometricAvailability.name))
                        } icon: { Icon(StadeIcon(symbol: model.biometricAvailability.symbol), size: 18) }
                    }
                    .buttonStyle(.action(.text))
                    .disabled(model.busy || remaining > 0)
                    .accessibilityIdentifier("biometricUnlock")
                }
                ResetButton(title: .forgotPin)
            }
            .padding(.top, 16)
        }
    }

    private func text(for message: AppModel.UnlockMessage) -> String {
        switch message {
        case .wrongPin: model.attemptsLeft > 0 ? model.strings(.wrongPinRemaining, model.attemptsLeft) : model.strings(.wrongPin)
        case .biometricInvalidated: model.strings(.biometricInvalidated, model.biometricAvailability.name)
        case .failed: model.strings(.operationFailed)
        }
    }
}

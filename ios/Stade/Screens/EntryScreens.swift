import StadeKit
import StadeUI
import SwiftUI

struct PinPad: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @ScaledMetric(relativeTo: .title) private var keyHeight: CGFloat = 60
    @Binding var pin: String
    var isInvalid = false
    var isDisabled = false
    let submitTitle: TextKey
    let onSubmit: (String) -> Void

    private let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]]

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                ForEach(0..<max(pin.count, PinPolicy.minimumLength), id: \.self) { index in
                    Circle()
                        .fill(index < pin.count ? palette.onBackground.color : palette.surfaceContainerHighest.color)
                        .overlay { Circle().stroke(isInvalid ? palette.error.color : palette.outline.color, lineWidth: 1) }
                        .frame(width: 12, height: 12)
                }
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.accessibility, Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("PIN")
            .accessibilityValue(model.strings(.digitsEntered, pin.count))
            .accessibilityIdentifier("pinDots")
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                ForEach(rows, id: \.self) { row in
                    GridRow { ForEach(row, id: \.self, content: key) }
                }
                GridRow {
                    Color.clear.frame(height: 1).accessibilityHidden(true)
                    key("0")
                    Button { if !pin.isEmpty { pin.removeLast() } } label: {
                        Image(systemName: "delete.left").font(.title2).frame(maxWidth: .infinity, minHeight: min(keyHeight, 84))
                    }
                    .buttonStyle(StadePressStyle())
                    .disabled(pin.isEmpty || isDisabled)
                    .accessibilityLabel(model.strings(.deleteDigit))
                    .accessibilityIdentifier("deleteDigit")
                }
            }
            .frame(maxWidth: 340)
            Button {
                let entered = pin
                pin = ""
                onSubmit(entered)
            } label: {
                if model.busy { ProgressView().tint(.gray) } else { Text(model.strings(submitTitle)) }
            }
            .buttonStyle(StadeFilledButtonStyle())
            .disabled(isDisabled || model.busy || !PinPolicy.accepts(pin))
            .accessibilityIdentifier("submitPin")
        }
        .frame(maxWidth: .infinity)
        .onDisappear { pin = "" }
    }

    private func key(_ digit: String) -> some View {
        Button { if pin.count < PinPolicy.maximumLength { pin += digit } } label: {
            Text(digit)
                .font(.title.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: min(keyHeight, 84))
                .background(palette.surfaceContainer.color, in: RoundedRectangle(cornerRadius: StadeRadius.large))
        }
        .buttonStyle(StadePressStyle())
        .disabled(isDisabled || model.busy)
        .keyboardShortcut(KeyEquivalent(Character(digit)), modifiers: [])
    }
}

struct EntryLayout<Content: View>: View {
    @ScaledMetric(relativeTo: .title) private var markSize: CGFloat = 64
    let title: String
    let message: String
    @ViewBuilder let content: Content

    var body: some View {
        Screen {
            VStack(spacing: 12) {
                VectorMark.stade.fill(.primary)
                    .frame(width: min(markSize, 96), height: min(markSize, 96))
                    .padding(.top, 32)
                    .accessibilityHidden(true)
                Text(title).font(StadeFont.headline).accessibilityAddTraits(.isHeader)
                Text(message).quiet()
                VStack(alignment: .leading, spacing: 12) { content }
                    .multilineTextAlignment(.leading)
                    .padding(.top, 8)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
        }
    }
}

struct OnboardingScreen: View {
    private enum Step {
        case nickname
        case pin
        case confirmation(String)
        case passphrase(URL)
    }

    @Environment(AppModel.self) private var model
    @State private var backup: OpenedBackup?
    @State private var importsBackup = false
    @State private var restoreError: BackupFailure?
    @State private var step = Step.nickname
    @State private var nickname = ""
    @State private var pin = ""
    @State private var mismatch = false

    var body: some View {
        switch step {
        case .nickname:
            EntryLayout(title: model.strings(.welcomeTitle), message: model.strings(.welcomeBody)) {
                FieldText(title: model.strings(.nickname), text: $nickname, identifier: "nickname", capitalization: .words)
                Button(model.strings(.next)) { step = .pin }
                    .buttonStyle(StadeFilledButtonStyle())
                    .disabled(DisplayName.sanitize(nickname).isEmpty)
                    .accessibilityIdentifier("continue")
                Button { importsBackup = true } label: { Text(model.strings(.restoreTitle)).tapArea() }
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("restore")
                if let restoreError { ErrorText(text: model.strings(restoreError.text)) }
            }
            .fileImporter(isPresented: $importsBackup, allowedContentTypes: [.data]) { result in
                guard case .success(let url) = result else { return }
                Task {
                    restoreError = nil
                    if let file = await model.importBackup(url) { step = .passphrase(file) } else { restoreError = .notABackup }
                }
            }
        case .passphrase(let file):
            RestorePassphraseScreen(file: file) { opened in
                backup = opened
                step = .pin
            } onFailure: { failure in
                restoreError = failure
                leaveRestore()
            }
        case .pin:
            EntryLayout(
                title: model.strings(.newPinTitle),
                message: model.strings(.newPinSubtitle, PinPolicy.minimumLength, PinPolicy.maximumLength)
            ) {
                if mismatch { ErrorText(text: model.strings(.pinMismatch)) }
                PinPad(pin: $pin, isInvalid: mismatch, submitTitle: .next) {
                    mismatch = false
                    step = .confirmation($0)
                }
                backButton { leaveRestore() }
            }
        case .confirmation(let first):
            EntryLayout(title: model.strings(.confirmPinTitle), message: model.strings(.confirmPinSubtitle)) {
                PinPad(pin: $pin, submitTitle: backup == nil ? .create : .restoreAction) { second in
                    guard first == second else {
                        mismatch = true
                        step = .pin
                        return
                    }
                    Task {
                        guard let backup else { return await model.create(pin: first, nickname: nickname) }
                        restoreError = await model.restore(backup.file, passphrase: backup.passphrase, pin: first)
                        if restoreError != nil { leaveRestore() }
                    }
                }
                backButton { step = .pin }
            }
        }
    }

    private func leaveRestore() {
        backup = nil
        model.forgetBackups()
        step = .nickname
    }

    private func backButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(model.strings(.back)).tapArea() }
            .frame(maxWidth: .infinity)
            .disabled(model.busy)
            .accessibilityIdentifier("back")
    }
}

struct LockScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var pin = ""

    var body: some View {
        EntryLayout(title: "Stade", message: model.strings(.unlockSubtitle)) {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let remaining = Int((model.lockoutUntil?.timeIntervalSince(timeline.date) ?? 0).rounded(.up))
                VStack(alignment: .leading, spacing: 12) {
                    if remaining > 0 {
                        ErrorText(text: model.strings(.retryIn, model.strings.remaining(remaining)))
                    } else if let message = model.unlockMessage {
                        ErrorText(text: text(for: message))
                    }
                    PinPad(
                        pin: $pin, isInvalid: model.unlockMessage != nil, submitTitle: .unlock
                    ) { entered in Task { await model.unlock(pin: entered) } }
                }
            }
            if model.canUseBiometrics {
                Button { Task { await model.unlockWithBiometrics() } } label: {
                    Label(
                        model.strings(.unlockWith, model.biometricAvailability.name),
                        systemImage: model.biometricAvailability.symbol
                    )
                }
                .buttonStyle(StadeFilledButtonStyle(.tonal))
                .disabled(model.busy)
                .accessibilityIdentifier("biometricUnlock")
            }
            ResetButton(title: .forgotPin)
        }
        .task(id: scenePhase) {
            if scenePhase == .active, model.suggestsBiometrics { await model.unlockWithBiometrics() }
        }
    }

    private func text(for message: AppModel.UnlockMessage) -> String {
        switch message {
        case .wrongPin: model.strings(.wrongPin)
        case .biometricInvalidated: model.strings(.biometricInvalidated, model.biometricAvailability.name)
        case .failed: model.strings(.operationFailed)
        }
    }
}

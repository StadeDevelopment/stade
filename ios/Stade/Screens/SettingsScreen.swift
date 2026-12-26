import StadeKit
import StadeSecurity
import StadeUI
import SwiftUI

struct SettingsScreen: View {
    private enum Dialog: String, Identifiable {
        case changePin
        case biometrics
        case duress
        case backup
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @State private var dialog: Dialog?
    @State private var confirmsWipe = false
    @State private var managesDuress = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Screen {
                StadeSectionLabel(model.strings(.settingsSecurity))
                choice(.settingsAutoLock, "timer", .top, selection: Binding {
                    model.snapshot.settings.autoLockSeconds
                } set: { seconds in
                    Task { await model.perform { try await $0.update { $0.autoLockSeconds = seconds } } }
                }, SessionSettings.autoLockOptions, label: autoLockLabel)
                biometricRow
                RowButton(
                    title: model.strings(.changePin), subtitle: model.strings(.changePinBody),
                    systemImage: "key.fill", position: .middle, identifier: "changePin"
                ) { dialog = .changePin } trailing: { Chevron() }
                RowButton(
                    title: model.strings(.backupTitle), subtitle: model.strings(.backupSubtitle),
                    systemImage: "externaldrive.fill", position: .middle, identifier: "backup"
                ) { dialog = .backup } trailing: { Chevron() }
                RowButton(
                    title: model.strings(.duressPinTitle),
                    subtitle: model.strings(model.snapshot.hasDuressPin ? .duressPinSet : .duressPinNotSet),
                    systemImage: "exclamationmark.shield.fill", position: .bottom, identifier: "duressPin"
                ) { if model.snapshot.hasDuressPin { managesDuress = true } else { dialog = .duress } } trailing: { Chevron() }
                Text(model.strings(.duressPinInfo)).font(StadeFont.bodySmall).quiet().padding(12)
                Text(model.strings(.settingsAutoLockHint)).font(StadeFont.bodySmall).quiet().padding(12)

                StadeSectionLabel(model.strings(.settingsConnection))
                StadeRow(
                    title: "Tor", subtitle: model.torStatus, systemImage: model.onionState == .online ? "network" : "network.slash",
                    position: .top
                )
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("tor")
                ToggleRow(
                    title: model.strings(.localToggle), subtitle: localState, systemImage: "wifi",
                    isOn: Binding { model.snapshot.settings.allowsLocalConnections } set: { allowed in
                        Task { await model.allowLocalConnections(allowed) }
                    },
                    position: .bottom, identifier: "localConnection"
                )
                Text(model.strings(.localHint)).font(StadeFont.bodySmall).quiet().padding(12)

                StadeSectionLabel(model.strings(.settingsAppearance))
                choice(.settingsTheme, "circle.lefthalf.filled", .top, selection: $model.theme, AppTheme.allCases) {
                    switch $0 {
                    case .system: model.strings(.themeSystem)
                    case .light: model.strings(.themeLight)
                    case .dark: model.strings(.themeDark)
                    }
                }
                choice(.settingsLanguage, "globe", .bottom, selection: $model.language, StadeLanguage.allCases) { $0.displayName }

                StadeSectionLabel(model.strings(.settingsAbout))
                StadeRow(
                    title: model.strings(.aboutPrivacy), subtitle: model.strings(.aboutPrivacyBody),
                    systemImage: "hand.raised.fill", position: .top
                )
                StadeRow(
                    title: model.strings(.aboutStorage), subtitle: model.strings(.aboutStorageBody),
                    systemImage: "iphone", position: .middle
                )
                NavigationLink { LicensesScreen() } label: {
                    StadeRow(title: model.strings(.openSourceLicenses), systemImage: "doc.text.fill", position: .middle) { Chevron() }
                }
                .buttonStyle(StadePressStyle())
                .accessibilityIdentifier("licenses")
                RowButton(
                    title: model.strings(.settingsWipe), subtitle: model.strings(.settingsWipeBody),
                    systemImage: "trash.fill", position: .bottom, destructive: true, identifier: "wipe"
                ) { confirmsWipe = true } trailing: { EmptyView() }

                VStack(spacing: 6) {
                    VectorMark.stade.fill(.secondary).frame(width: 24, height: 24).accessibilityHidden(true)
                    Text("Stade \(version)")
                    Text(model.strings(.byStade))
                }
                .font(StadeFont.bodySmall)
                .quiet()
                .frame(maxWidth: .infinity)
                .padding(.top, 28)
            }
            .navigationTitle(model.strings(.tabSettings))
            .alert(model.strings(.duressPinTitle), isPresented: $managesDuress) {
                Button(model.strings(.duressPinReplace)) { dialog = .duress }
                Button(model.strings(.duressPinRemove), role: .destructive) { Task { await model.clearDuressPin() } }
                Button(model.strings(.cancel), role: .cancel) {}
            } message: {
                Text(model.strings(.duressPinSet))
            }
            .alert(model.strings(.settingsWipe), isPresented: $confirmsWipe) {
                Button(model.strings(.settingsWipe), role: .destructive) { Task { await model.wipe() } }
                Button(model.strings(.cancel), role: .cancel) {}
            } message: {
                Text(model.strings(.settingsWipeBody))
            }
        }
        .sheet(item: $dialog) { dialog in
            switch dialog {
            case .changePin: NewPinSheet(purpose: .unlock)
            case .duress: NewPinSheet(purpose: .duress)
            case .biometrics: BiometricSheet()
            case .backup: BackupSheet()
            }
        }
    }

    private var localState: String {
        switch model.localNetwork {
        case .off: model.strings(.localToggleOff)
        case .starting: model.strings(.localToggleStarting)
        case .failed: model.strings(.localToggleFailed)
        case .ready(let addresses):
            addresses.isEmpty
                ? model.strings(.localToggleNoAddress)
                : model.strings(.localToggleOn, addresses.map(\.shortText).joined(separator: ", "))
        }
    }

    @ViewBuilder private var biometricRow: some View {
        let availability = model.biometricAvailability
        switch availability {
        case .unavailable: EmptyView()
        case .notEnrolled:
            StadeRow(
                title: availability.name, subtitle: model.strings(.biometricNotEnrolled, availability.name),
                systemImage: availability.symbol, position: .middle
            )
        case .ready:
            ToggleRow(
                title: availability.name, subtitle: model.strings(.biometricBody, availability.name),
                systemImage: availability.symbol,
                isOn: Binding { model.biometricsEnabled } set: { enabled in
                    if enabled { dialog = .biometrics } else { model.disableBiometrics() }
                },
                position: .middle, identifier: "biometrics"
            )
        }
    }

    private func choice<Value: Hashable>(
        _ title: TextKey, _ symbol: String, _ position: GroupPosition, selection: Binding<Value>,
        _ values: [Value], label: @escaping (Value) -> String
    ) -> some View {
        Menu {
            Picker(model.strings(title), selection: selection) {
                ForEach(values, id: \.self) { Text(label($0)).tag($0) }
            }
        } label: {
            StadeRow(title: model.strings(title), subtitle: label(selection.wrappedValue), systemImage: symbol, position: position) {
                Image(systemName: "chevron.up.chevron.down").font(.footnote).quiet().accessibilityHidden(true)
            }
        }
        .buttonStyle(StadePressStyle())
        .accessibilityIdentifier(title.rawValue)
    }

    private func autoLockLabel(_ seconds: Int) -> String {
        switch seconds {
        case ..<0: model.strings(.autoLockNever)
        case 0: model.strings(.autoLockImmediate)
        case ..<60: model.strings(.autoLockSeconds, seconds)
        case ..<3600: model.strings.plural(.autoLockMinutes, seconds / 60)
        default: model.strings.plural(.autoLockHours, seconds / 3600)
        }
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}

struct PinSheet<Content: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let title: String
    let message: String
    let error: TextKey?
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            Screen {
                VStack(spacing: 12) {
                    Text(message).quiet().multilineTextAlignment(.center)
                    if let error { ErrorText(text: model.strings(error)) }
                    content
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.strings(.cancel)) { dismiss() }.accessibilityIdentifier("cancel")
                }
            }
        }
    }
}

private struct NewPinSheet: View {
    enum Purpose {
        case unlock
        case duress
    }

    private enum Step {
        case current
        case new(current: String)
        case confirmation(current: String, new: String)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var step = Step.current
    @State private var pin = ""
    @State private var error: TextKey?
    @State private var working = false
    let purpose: Purpose

    var body: some View {
        switch step {
        case .current:
            PinSheet(title: model.strings(.currentPinTitle), message: model.strings(.currentPinSubtitle), error: error) {
                PinPad(pin: $pin, isInvalid: error != nil, submitTitle: .next) { advance(to: .new(current: $0)) }
            }
        case .new(let current):
            PinSheet(
                title: model.strings(purpose == .duress ? .duressPinTitle : .newPinTitle),
                message: model.strings(
                    purpose == .duress ? .duressPinNewSubtitle : .newPinSubtitle, PinPolicy.minimumLength, PinPolicy.maximumLength
                ),
                error: error
            ) {
                PinPad(pin: $pin, isInvalid: error != nil, submitTitle: .next) { advance(to: .confirmation(current: current, new: $0)) }
            }
        case .confirmation(let current, let new):
            PinSheet(title: model.strings(purpose == .duress ? .duressPinConfirmTitle : .confirmPinTitle), message: model.strings(.confirmPinSubtitle), error: error) {
                PinPad(pin: $pin, isDisabled: working, submitTitle: .save) { repeated in
                    guard repeated == new else {
                        advance(to: .new(current: current))
                        error = .pinMismatch
                        return
                    }
                    save(current: current, new: new)
                }
            }
            .interactiveDismissDisabled(working)
        }
    }

    private func advance(to next: Step) {
        pin = ""
        error = nil
        step = next
    }

    private func save(current: String, new: String) {
        working = true
        Task {
            let result = switch purpose {
            case .unlock: await model.changePin(current: current, new: new)
            case .duress: await model.setDuressPin(new, current: current)
            }
            working = false
            switch result {
            case .done: dismiss()
            case .pinsMustDiffer:
                advance(to: .new(current: current))
                error = .pinsMustDiffer
            case .wrongPin, .cancelled, .failed:
                advance(to: .current)
                error = result == .wrongPin ? .wrongPin : .operationFailed
            }
        }
    }
}

private struct BiometricSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var error: TextKey?
    @State private var working = false

    var body: some View {
        let name = model.biometricAvailability.name
        PinSheet(title: name, message: model.strings(.biometricNeedsPin, name), error: error) {
            PinPad(pin: $pin, isInvalid: error != nil, isDisabled: working, submitTitle: .next, onSubmit: enable)
        }
    }

    private func enable(_ entered: String) {
        working = true
        error = nil
        Task {
            switch await model.enableBiometrics(pin: entered) {
            case .done: dismiss()
            case .cancelled: break
            case .wrongPin: error = .wrongPin
            case .pinsMustDiffer, .failed: error = .operationFailed
            }
            working = false
        }
    }
}

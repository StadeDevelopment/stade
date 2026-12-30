import StadeKit
import StadeSecurity
import StadeUI
import SwiftUI

struct SecurityScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var managesDuress = false
    @State private var explainsDuress = false
    @State private var explainsNever = false
    @State private var sendsTyping = true

    var body: some View {
        PinGate(isRequired: true, biometrics: model.gateBiometrics, onBack: model.back) { await model.confirm(pin: $0) == .done } content: { settings }
            .navigationTitle(model.strings(.securityTitle))
    }

    private var settings: some View {
        Panel(title: model.strings(.securityTitle), top: 12) {
            SectionLabel(model.strings(.pinSection))
            RowButton(
                title: model.strings(.changePin), subtitle: model.strings(.changePinBody), icon: .fingerprint,
                tint: palette.primary.color, position: .top, identifier: "changePin"
            ) { model.open(.changePin) } trailing: { Chevron() }
            biometrics
            ScrambleKeypadRow(preferences: PlatformPreferences(defaults: model.defaults), position: .bottom)
            SectionLabel(model.strings(.privacySection))
            PrivacySettingsRows(
                typingSignal: Binding { sendsTyping } set: { sends in
                    sendsTyping = sends
                    Task { await model.perform { try await $0.setSendsTyping(sends) } }
                },
                transportsLocked: model.setting(\.transportsLocked), conversationShortcuts: model.setting(\.conversationShortcuts), isLast: false
            )
            duress
            SectionLabel(model.strings(.sessionSection))
            autoLock
            RowButton(
                title: model.strings(.lockNow), icon: .lock, tint: palette.primary.color, position: .middle, identifier: "lockNow"
            ) { model.lockNow() } trailing: { EmptyView() }
            ToggleRow(
                title: model.strings(.lockOnShutdownTitle), subtitle: model.strings(.lockOnShutdownSubtitle), icon: .powerSettingsNew,
                isOn: model.setting(\.locksWithPhone), position: .bottom, identifier: "lockWithPhone"
            )
        }
        .task { sendsTyping = (try? await model.session?.preferences().sendsTyping) ?? true }
        .dialog(isPresented: $managesDuress) { manageDuress }
        .information(
            model.strings(.duressPinInfoTitle), message: model.strings(.duressPinInfo), isPresented: $explainsDuress,
            close: model.strings(.understood)
        )
        .information(
            model.strings(.autoLockInfoTitle), message: model.strings(.autoLockInfo), isPresented: $explainsNever,
            close: model.strings(.understood)
        )
    }

    @ViewBuilder private var biometrics: some View {
        let availability = model.biometricAvailability
        switch availability {
        case .unavailable: EmptyView()
        case .notEnrolled:
            Row(
                title: availability.name, subtitle: model.strings(.biometricNotEnrolled, availability.name),
                icon: StadeIcon(symbol: availability.symbol), tint: palette.primary.color, position: .middle
            )
        case .ready:
            ToggleRow(
                title: model.strings(.unlockWith, availability.name),
                subtitle: model.biometricsEnabled ? model.strings(.biometricBody, availability.name) : model.strings(.biometricOff),
                icon: StadeIcon(symbol: availability.symbol),
                isOn: Binding { model.biometricsEnabled } set: { enabled in
                    if enabled { model.open(.biometrics) } else { model.disableBiometrics() }
                },
                position: .middle, identifier: "biometrics"
            )
        }
    }

    private var duress: some View {
        RowButton(
            title: model.strings(.duressPinTitle),
            subtitle: model.strings(model.snapshot.hasDuressPin ? .duressPinSet : .duressPinNotSet),
            icon: .reportProblem, tint: palette.error.color, position: .bottom, identifier: "duressPin"
        ) {
            if model.snapshot.hasDuressPin { managesDuress = true } else { model.open(.duressPin) }
        } trailing: { Color.clear.frame(width: 32, height: 1) }
            .overlay(alignment: .trailing) { info(.duressPinInfoTitle, "duressInfo") { explainsDuress = true } }
    }

    private var autoLock: some View {
        Menu {
            Picker(model.strings(.settingsAutoLock), selection: Binding {
                model.snapshot.settings.autoLockSeconds
            } set: { seconds in
                Task { await model.perform { try await $0.update { $0.autoLockSeconds = seconds } } }
            }) {
                ForEach(SessionSettings.autoLockOptions, id: \.self) { Text(label($0)).tag($0) }
            }
        } label: {
            Row(
                title: model.strings(.settingsAutoLock),
                subtitle: model.strings(.autoLockSubtitle, label(model.snapshot.settings.autoLockSeconds)),
                icon: .timer, tint: palette.primary.color, position: .top
            ) { Color.clear.frame(width: 32, height: 1) }
        }
        .buttonStyle(StadePressStyle())
        .accessibilityIdentifier("settingsAutoLock")
        .overlay(alignment: .trailing) { info(.autoLockInfoTitle, "autoLockInfo") { explainsNever = true } }
    }

    private func info(_ label: TextKey, _ identifier: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Icon(.info, size: 20)
                .foregroundStyle(palette.onSurfaceVariant.color.opacity(0.6))
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .padding(.trailing, 8)
        .accessibilityLabel(model.strings(label))
        .accessibilityIdentifier(identifier)
    }

    private var manageDuress: some View {
        MessageDialog(icon: .reportProblem, isDestructive: true, title: model.strings(.duressPinManageTitle)) {
            Text(model.strings(.duressPinManageBody))
        } actions: {
            Button(model.strings(.duressPinRemove)) {
                managesDuress = false
                Task { await model.clearDuressPin() }
            }
            .buttonStyle(.action(.text))
            .tint(palette.error.color)
            .accessibilityIdentifier("removeDuressPin")
            Button(model.strings(.duressPinReplace)) {
                managesDuress = false
                model.open(.duressPin)
            }
            .buttonStyle(.action(.text))
            .accessibilityIdentifier("replaceDuressPin")
        }
    }

    private func label(_ seconds: Int) -> String { model.strings.autoLock(seconds: seconds) }
}

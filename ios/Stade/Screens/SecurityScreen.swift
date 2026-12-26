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

    var body: some View {
        Panel(title: model.strings(.securityTitle), top: 12) {
            SectionLabel(model.strings(.pinSection))
            RowButton(
                title: model.strings(.changePin), subtitle: model.strings(.changePinBody), systemImage: "circle.grid.3x3.fill",
                tint: palette.primary.color, position: hasBiometrics ? .top : .single, identifier: "changePin"
            ) { model.open(.changePin) } trailing: { Chevron() }
            biometrics
            SectionLabel(model.strings(.privacySection))
            duress
            SectionLabel(model.strings(.sessionSection))
            autoLock
            RowButton(
                title: model.strings(.lockNow), systemImage: "lock.fill", tint: palette.primary.color, position: .bottom, identifier: "lockNow"
            ) { model.lockNow() } trailing: { EmptyView() }
        }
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

    private var hasBiometrics: Bool { model.biometricAvailability != .unavailable }

    @ViewBuilder private var biometrics: some View {
        let availability = model.biometricAvailability
        switch availability {
        case .unavailable: EmptyView()
        case .notEnrolled:
            Row(
                title: availability.name, subtitle: model.strings(.biometricNotEnrolled, availability.name),
                systemImage: availability.symbol, tint: palette.primary.color, position: .bottom
            )
        case .ready:
            ToggleRow(
                title: model.strings(.unlockWith, availability.name),
                subtitle: model.biometricsEnabled ? model.strings(.biometricBody, availability.name) : model.strings(.biometricOff),
                systemImage: availability.symbol,
                isOn: Binding { model.biometricsEnabled } set: { enabled in
                    if enabled { model.open(.biometrics) } else { model.disableBiometrics() }
                },
                position: .bottom, identifier: "biometrics"
            )
        }
    }

    private var duress: some View {
        RowButton(
            title: model.strings(.duressPinTitle),
            subtitle: model.strings(model.snapshot.hasDuressPin ? .duressPinSet : .duressPinNotSet),
            systemImage: "exclamationmark.triangle.fill", tint: palette.error.color, identifier: "duressPin"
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
                systemImage: "timer", tint: palette.primary.color, position: .top
            ) { Color.clear.frame(width: 32, height: 1) }
        }
        .buttonStyle(StadePressStyle())
        .accessibilityIdentifier("settingsAutoLock")
        .overlay(alignment: .trailing) { info(.autoLockInfoTitle, "autoLockInfo") { explainsNever = true } }
    }

    private func info(_ label: TextKey, _ identifier: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "info.circle.fill")
                .icon(20)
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
        MessageDialog(symbol: "exclamationmark.triangle.fill", isDestructive: true, title: model.strings(.duressPinManageTitle)) {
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

    private func label(_ seconds: Int) -> String {
        switch seconds {
        case ..<0: model.strings(.autoLockNever)
        case 0: model.strings(.autoLockImmediate)
        case ..<60: model.strings(.autoLockSeconds, seconds)
        case ..<3600: model.strings.plural(.autoLockMinutes, seconds / 60)
        default: model.strings.plural(.autoLockHours, seconds / 3600)
        }
    }
}

import StadeKit
import StadeUI
import SwiftUI

struct TransportsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette

    var body: some View {
        PinGate(isRequired: model.snapshot.settings.platform.transportsLocked, biometrics: model.gateBiometrics, onBack: model.back) {
            await model.confirm(pin: $0) == .done
        } content: {
            Panel(title: model.strings(.transportsTitle), tone: palette.surface, top: 16) {
                VStack(spacing: 8) {
                    TorCard().padding(.horizontal, -16)
                    tor
                    local
                }
            }
            .overlay(alignment: .trailing) { PeekingStadey() }
            .clipped()
        }
        .navigationTitle(model.strings(.transportsTitle))
    }

    private var local: some View {
        card {
            HStack(spacing: 12) {
                heading(model.strings(.localToggle), localState)
                Toggle(model.strings(.localToggle), isOn: Binding { model.snapshot.settings.allowsLocalConnections } set: { allowed in
                    Task { await model.allowLocalConnections(allowed) }
                })
                .labelsHidden()
                .toggleStyle(TrackToggleStyle())
                .accessibilityIdentifier("localConnection")
            }
            note(model.strings(.localHint)).padding(.top, 8)
        }
    }

    private var tor: some View {
        card {
            HStack(spacing: 12) {
                heading(model.strings(.torLabel), torState).accessibilityElement(children: .combine).accessibilityIdentifier("tor")
                Toggle(model.strings(.torLabel), isOn: Binding { model.snapshot.settings.platform.torEnabled } set: { allowed in
                    Task { await model.allowTor(allowed) }
                })
                .labelsHidden()
                .toggleStyle(TrackToggleStyle())
                .accessibilityIdentifier("torSwitch")
            }
            if let hint = model.torHint { note(model.strings(hint)).padding(.top, 8) }
            note(model.strings(.torNote)).padding(.top, 12)
            note(model.strings(.bridgesNotSupportedNote)).padding(.top, 12)
        }
    }

    private var torState: String {
        if case .failed = model.onionState { return model.strings(.transportUnavailable, model.torStatus) }
        return model.torStatus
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

    private func heading(_ title: String, _ state: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).typography(.titleSmall)
            note(state)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .typography(.bodySmall)
            .foregroundStyle(palette.onSurfaceVariant.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding(16)
            .background(palette.surfaceContainerHighest.color, in: RoundedRectangle(cornerRadius: 16))
    }
}

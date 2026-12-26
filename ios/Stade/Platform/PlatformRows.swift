import StadeKit
import StadeUI
import SwiftUI

struct PlatformGroup<Content: View>: View {
    @Environment(\.stadePalette) private var palette
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            StadeSectionLabel(title)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PlatformRow<Trailing: View>: View {
    @Environment(\.stadePalette) private var palette
    let symbol: String?
    let title: String
    var subtitle: String?
    var position = GroupPosition.single
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 16) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(palette.primary.color)
                    .frame(width: 42, height: 42)
                    .background(palette.primary.color.opacity(0.12), in: Circle())
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).platformText(.titleMedium).foregroundStyle(palette.onBackground.color)
                if let subtitle { Text(subtitle).platformText(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color) }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 68)
        .background(palette.surfaceContainerHigh.color, in: position.shape)
        .contentShape(position.shape)
    }
}

struct PlatformSwitchRow: View {
    let symbol: String
    let title: String
    let subtitle: String
    var position = GroupPosition.single
    let identifier: String
    @Binding var isOn: Bool

    var body: some View {
        PlatformRow(symbol: symbol, title: title, subtitle: subtitle, position: position) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .tint(StadeSignal.excellent)
                .accessibilityHint(subtitle)
                .accessibilityIdentifier(identifier)
        }
    }
}

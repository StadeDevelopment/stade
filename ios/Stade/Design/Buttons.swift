import StadeUI
import SwiftUI

struct ActionButtonStyle: ButtonStyle {
    enum Kind {
        case filled
        case tonal
        case outlined
        case text
        case destructive
        case destructiveOutline
    }

    @Environment(\.stadePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    var kind = Kind.filled
    var radius: CGFloat = 22
    var fills = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        configuration.label
            .typography(.labelLarge)
            .multilineTextAlignment(.center)
            .padding(.horizontal, kind == .text ? 12 : 24)
            .padding(.vertical, 8)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: 44)
            .foregroundStyle(isEnabled ? content : palette.onBackground.color.opacity(0.38))
            .background(isEnabled || container == .clear ? container : palette.onBackground.color.opacity(0.12), in: shape)
            .overlay { if let outline { shape.strokeBorder(outline, lineWidth: 1) } }
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.75 : 1)
    }

    private var content: Color {
        switch kind {
        case .filled: palette.onPrimary.color
        case .tonal: palette.onSecondaryContainer.color
        case .outlined, .text: palette.primary.color
        case .destructive: palette.onError.color
        case .destructiveOutline: palette.error.color
        }
    }

    private var container: Color {
        switch kind {
        case .filled: palette.primary.color
        case .tonal: palette.secondaryContainer.color
        case .destructive: palette.error.color
        case .outlined, .text, .destructiveOutline: .clear
        }
    }

    private var outline: Color? {
        switch kind {
        case .outlined, .destructiveOutline: palette.outline.color
        default: nil
        }
    }
}

extension ButtonStyle where Self == ActionButtonStyle {
    static func action(_ kind: ActionButtonStyle.Kind = .filled, radius: CGFloat = 22, fills: Bool = false) -> ActionButtonStyle {
        ActionButtonStyle(kind: kind, radius: radius, fills: fills)
    }
}

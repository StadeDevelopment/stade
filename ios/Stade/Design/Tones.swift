import StadeUI
import SwiftUI

extension StadePalette {
    var primaryContainer: TonePair { TonePair(0xe2e2e2, 0x2c2c2c) }
    var onPrimaryContainer: TonePair { TonePair(0x000000, 0xf2f2f2) }
    var surface: TonePair { TonePair(0xffffff, 0x121212) }
    var surfaceContainerLow: TonePair { TonePair(0xf6f6f6, 0x121212) }
    var tertiary: TonePair { TonePair(0x565656, 0xaeaeae) }
    var tertiaryContainer: TonePair { TonePair(0xcfcfcf, 0x3a3a3a) }
    var onTertiaryContainer: TonePair { TonePair(0x151515, 0xf2f2f2) }
    var outlineVariant: TonePair { TonePair(0xdadada, 0x2e2e2e) }
    var online: Color { TonePair(0x22c55e, 0x22c55e).color }
    var offline: Color { TonePair(0x98a2b3, 0x98a2b3).color }
    var ready: Color { TonePair(0x29a36a, 0x29a36a).color }
    var pending: Color { TonePair(0xe0a22c, 0xe0a22c).color }
    var broken: Color { TonePair(0xd6453d, 0xd6453d).color }
}

enum TypeStyle {
    case headlineSmall
    case titleLarge
    case titleMedium
    case titleSmall
    case bodyLarge
    case bodyMedium
    case bodySmall
    case labelLarge
    case labelMedium
    case labelSmall

    var size: CGFloat {
        switch self {
        case .headlineSmall: 24
        case .titleLarge: 22
        case .titleMedium: 17
        case .bodyLarge: 16
        case .titleSmall, .bodyMedium, .labelLarge: 14
        case .bodySmall: 13
        case .labelMedium: 12
        case .labelSmall: 11
        }
    }

    var weight: Font.Weight {
        switch self {
        case .headlineSmall, .bodyLarge, .bodyMedium, .bodySmall: .regular
        case .titleLarge, .titleMedium, .titleSmall: .semibold
        case .labelLarge, .labelMedium, .labelSmall: .medium
        }
    }

    var textStyle: Font.TextStyle {
        switch self {
        case .headlineSmall: .title
        case .titleLarge: .title2
        case .titleMedium: .headline
        case .bodyLarge: .callout
        case .titleSmall, .bodyMedium, .labelLarge: .subheadline
        case .bodySmall: .footnote
        case .labelMedium: .caption
        case .labelSmall: .caption2
        }
    }
}

private struct Typography: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design

    init(_ style: TypeStyle, _ weight: Font.Weight?, _ design: Font.Design) {
        _size = ScaledMetric(wrappedValue: style.size, relativeTo: style.textStyle)
        self.weight = weight ?? style.weight
        self.design = design
    }

    func body(content: Content) -> some View { content.font(.system(size: size, weight: weight, design: design)) }
}

extension View {
    func typography(_ style: TypeStyle, weight: Font.Weight? = nil, design: Font.Design = .default) -> some View {
        modifier(Typography(style, weight, design))
    }

    func icon(_ size: CGFloat, weight: Font.Weight = .medium) -> some View {
        font(.system(size: size * 0.8, weight: weight)).frame(width: size, height: size)
    }
}

struct BrandMark: View {
    @Environment(\.stadePalette) private var palette
    let size: CGFloat

    var body: some View {
        Image("BrandMark")
            .resizable()
            .scaledToFit()
            .foregroundStyle(palette.primary.color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

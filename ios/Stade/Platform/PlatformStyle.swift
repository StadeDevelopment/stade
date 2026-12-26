import StadeKit
import StadeUI
import SwiftUI

enum PlatformTone {
    static let primaryContainer = TonePair(0xe2e2e2, 0x2c2c2c).color
    static let onPrimaryContainer = TonePair(0x000000, 0xf2f2f2).color
    static let surface = TonePair(0xffffff, 0x121212).color
    static let surfaceLow = TonePair(0xf6f6f6, 0x121212).color
}

enum PlatformText {
    case titleLarge
    case titleMedium
    case titleSmall
    case bodyLarge
    case bodyMedium
    case bodySmall
    case labelSmall

    fileprivate var size: CGFloat {
        switch self {
        case .titleLarge: 22
        case .titleMedium: 17
        case .bodyLarge: 16
        case .titleSmall, .bodyMedium: 14
        case .bodySmall: 13
        case .labelSmall: 11
        }
    }

    fileprivate var weight: Font.Weight {
        switch self {
        case .titleLarge, .titleMedium, .titleSmall: .semibold
        case .bodyLarge, .bodyMedium, .bodySmall: .regular
        case .labelSmall: .medium
        }
    }
}

private struct PlatformTextStyle: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight

    init(_ text: PlatformText, _ weight: Font.Weight?) {
        _size = ScaledMetric(wrappedValue: text.size, relativeTo: .body)
        self.weight = weight ?? text.weight
    }

    func body(content: Content) -> some View { content.font(.system(size: size, weight: weight)) }
}

extension View {
    func platformText(_ text: PlatformText, weight: Font.Weight? = nil) -> some View {
        modifier(PlatformTextStyle(text, weight))
    }

    func appLocale(_ locale: AppLocale) -> some View {
        environment(\.appStrings, .cached(locale))
            .environment(\.locale, locale.locale)
            .environment(\.layoutDirection, locale.isRightToLeft ? .rightToLeft : .leftToRight)
    }
}

extension AppStrings {
    @MainActor private static var loaded = [AppLocale: AppStrings]()

    @MainActor static func cached(_ locale: AppLocale) -> AppStrings {
        if let known = loaded[locale] { return known }
        let strings = AppStrings(locale)
        loaded[locale] = strings
        return strings
    }
}

private struct AppStringsKey: EnvironmentKey {
    static let defaultValue = AppStrings(PlatformPreferences().locale)
}

extension EnvironmentValues {
    var appStrings: AppStrings {
        get { self[AppStringsKey.self] }
        set { self[AppStringsKey.self] = newValue }
    }
}

struct PlatformAvatar: View {
    private static let pairs: [(UInt32, UInt32)] = [
        (0x1e6091, 0x61a5c2), (0x166b5c, 0x5bc0ab), (0x7a3e9d, 0xb695d8), (0x9c4221, 0xe3956a),
        (0x8e2a4a, 0xd66a8c), (0x1f4f8f, 0x6fa3dd), (0x4d6b1f, 0xa8c46c), (0x7a4d00, 0xd9a24e)
    ]

    let name: String
    let size: CGFloat
    var paletteIndex: Int?
    var symbol: String?

    var body: some View {
        let slot = paletteIndex ?? Int(name.utf16.reduce(Int32(0)) { ($0 &* 31 &+ Int32($1)) & 0x7fff_ffff })
        let pair = Self.pairs[((slot % Self.pairs.count) + Self.pairs.count) % Self.pairs.count]
        Circle()
            .fill(LinearGradient(
                colors: [TonePair(pair.0, pair.0).color, TonePair(pair.1, pair.1).color],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
            .overlay {
                Group {
                    if let symbol { Image(systemName: symbol) } else {
                        Text(name.first { $0.isLetter || $0.isNumber }.map { $0.uppercased() } ?? "?")
                    }
                }
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct PlatformDialogAction {
    let title: String
    let identifier: String
    var isDestructive = false
    let perform: () -> Void
}

struct PlatformDialog<Content: View>: View {
    @Environment(\.stadePalette) private var palette
    let title: String
    var symbol: String?
    var dismiss: PlatformDialogAction?
    var confirm: PlatformDialogAction?
    var onOutsideTap: (() -> Void)?
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea().onTapGesture { onOutsideTap?() }.accessibilityHidden(true)
            VStack(alignment: symbol == nil ? .leading : .center, spacing: 16) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(PlatformTone.onPrimaryContainer)
                        .frame(width: 56, height: 56)
                        .background(PlatformTone.primaryContainer, in: Circle())
                        .accessibilityHidden(true)
                }
                Text(title)
                    .platformText(.titleLarge, weight: .regular)
                    .multilineTextAlignment(symbol == nil ? .leading : .center)
                    .accessibilityAddTraits(.isHeader)
                ViewThatFits(in: .vertical) {
                    contentColumn
                    ScrollView { contentColumn }
                }
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    if let dismiss { button(dismiss) }
                    if let confirm { button(confirm) }
                }
            }
            .padding(24)
            .frame(maxWidth: 400)
            .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .padding(24)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }

    private var contentColumn: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .platformText(.bodyMedium)
            .foregroundStyle(palette.onSurfaceVariant.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func button(_ action: PlatformDialogAction) -> some View {
        Button(action: action.perform) {
            Text(action.title)
                .platformText(.titleSmall)
                .foregroundStyle(action.isDestructive ? palette.error.color : palette.primary.color)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityIdentifier(action.identifier)
    }
}

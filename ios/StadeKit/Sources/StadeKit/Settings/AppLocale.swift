import Foundation

public enum AppLocale: String, CaseIterable, Codable, Identifiable, Sendable {
    case english = "en"
    case turkish = "tr"
    case korean = "ko"
    case persian = "fa"
    case arabic = "ar"

    public var id: String { rawValue }
    public var isRightToLeft: Bool { self == .persian || self == .arabic }

    public var displayName: String {
        switch self {
        case .english: "English"
        case .turkish: "Türkçe"
        case .korean: "한국어"
        case .persian: "فارسی"
        case .arabic: "العربية"
        }
    }

    public var englishName: String {
        switch self {
        case .english: "English"
        case .turkish: "Turkish"
        case .korean: "Korean"
        case .persian: "Persian"
        case .arabic: "Arabic"
        }
    }

    public var locale: Locale { Locale(identifier: rawValue) }

    public static func preferred(from identifiers: [String] = Locale.preferredLanguages) -> AppLocale {
        guard let first = identifiers.first else { return .english }
        let code = first.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() } ?? ""
        return AppLocale(rawValue: code) ?? .english
    }

    public static func matching(_ query: String) -> [AppLocale] {
        let folded = fold(query)
        guard !folded.isEmpty else { return allCases }
        return allCases.filter {
            fold($0.displayName).contains(folded) || fold($0.englishName).contains(folded) || $0.rawValue.hasPrefix(folded)
        }
    }

    private static func fold(_ value: String) -> String {
        KotlinText.trimmed(String(String.UnicodeScalarView(value.lowercased().unicodeScalars.map { folding[$0] ?? $0 })))
    }

    private static let folding: [Unicode.Scalar: Unicode.Scalar] = [
        "\u{131}": "i", "\u{fc}": "u", "\u{f6}": "o", "\u{e7}": "c", "\u{15f}": "s", "\u{11f}": "g",
        "\u{e2}": "a", "\u{ee}": "i", "\u{fb}": "u", "\u{e9}": "e", "\u{e8}": "e",
        "\u{622}": "\u{627}", "\u{623}": "\u{627}", "\u{625}": "\u{627}",
        "\u{64a}": "\u{6cc}", "\u{643}": "\u{6a9}", "\u{629}": "\u{647}"
    ]
}

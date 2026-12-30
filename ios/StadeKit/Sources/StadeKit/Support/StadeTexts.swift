import Foundation

public typealias AppStrings = StadeTexts
public typealias ChatStrings = StadeTexts

public struct StadeTexts: Sendable {
    private static let cache = Cache()

    public let language: AppLocale
    private let table: [String: String]

    public init(_ language: AppLocale) {
        self.language = language
        table = Self.cache.table(language)
    }

    public var locale: Locale { language.locale }
    public var isRightToLeft: Bool { language.isRightToLeft }

    var keys: Set<String> { Set(table.keys) }

    public func callAsFunction(_ key: TextKey) -> String { template(key.rawValue) }

    public func callAsFunction(_ key: TextKey, _ arguments: any CustomStringConvertible...) -> String {
        if arguments.count == 1, "\(arguments[0])" == "1", !(arguments[0] is String), let single = table[key.rawValue + ".one"] {
            return single
        }
        return Self.fill(template(key.rawValue), arguments.map(\.description))
    }

    public func plural(_ key: TextKey, _ count: Int) -> String { self(key, count) }

    public func remaining(seconds: Int) -> String {
        switch seconds {
        case ..<60: Self.fill(template("remainingSeconds"), ["\(seconds)"])
        case ..<3600: Self.fill(template("remainingMinutes"), ["\(seconds / 60)", "\(seconds % 60)"])
        default: Self.fill(template("remainingHours"), ["\(seconds / 3600)", "\(seconds % 3600 / 60)"])
        }
    }

    public func autoLock(seconds: Int) -> String { template("sessionTimeout.\(seconds)") }

    private func template(_ key: String) -> String { table[key] ?? key }

    static func fill(_ template: String, _ arguments: [String]) -> String {
        var output = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            output += rest[..<open]
            let inner = rest[rest.index(after: open)...]
            if let close = inner.firstIndex(of: "}"), let index = Int(inner[..<close]), arguments.indices.contains(index) {
                output += arguments[index]
                rest = inner[inner.index(after: close)...]
            } else {
                output += "{"
                rest = inner
            }
        }
        return output + rest
    }

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var tables = [AppLocale: [String: String]]()

        func table(_ language: AppLocale) -> [String: String] {
            lock.withLock {
                if let known = tables[language] { return known }
                let table = Bundle.module.url(forResource: language.rawValue, withExtension: "json", subdirectory: "Strings")
                    .flatMap { try? Data(contentsOf: $0) }
                    .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
                tables[language] = table
                return table
            }
        }
    }
}

extension StadeTexts {
    public var labels: ChatText.Labels {
        ChatText.Labels(
            photo: self(.photoMessage), voice: self(.voiceMessage), video: self(.videoMessage), sticker: self(.stickerMessage),
            unsupported: self(.unsupportedMessage)
        )
    }
}

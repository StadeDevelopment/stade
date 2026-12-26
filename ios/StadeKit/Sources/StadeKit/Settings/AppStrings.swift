import Foundation

public struct AppStrings: Sendable {
    public let locale: AppLocale
    private let table: [String: String]

    public init(_ locale: AppLocale) {
        self.locale = locale
        table = Bundle.module.url(forResource: locale.rawValue, withExtension: "json", subdirectory: "Strings")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    public func callAsFunction(_ text: AppText) -> String { template(text.rawValue) }

    public func callAsFunction(_ text: AppText, _ arguments: any CustomStringConvertible...) -> String {
        if arguments.count == 1, "\(arguments[0])" == "1", !(arguments[0] is String), let single = table[text.rawValue + ".one"] {
            return single
        }
        return Self.fill(template(text.rawValue), arguments.map(\.description))
    }

    public func remaining(seconds: Int) -> String {
        switch seconds {
        case ..<60: Self.fill(template("remainingSeconds"), ["\(seconds)"])
        case ..<3600: Self.fill(template("remainingMinutes"), ["\(seconds / 60)", "\(seconds % 60)"])
        default: Self.fill(template("remainingHours"), ["\(seconds / 3600)", "\(seconds % 3600 / 60)"])
        }
    }

    public func autoLock(seconds: Int) -> String { template("sessionTimeout.\(seconds)") }

    var keys: Set<String> { Set(table.keys) }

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
}

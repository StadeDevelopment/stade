import Foundation

public struct LinkSpan: Equatable, Sendable {
    public let range: NSRange
    public let url: String
}

public enum LinkFinder {
    private static let space = " \\t\\n\\x{0B}\\f\\r"
    private static let pattern = try! NSRegularExpression(
        pattern: "(?:[hH][tT][tT][pP][sS]?://|[wW][wW][wW]\\.)[^\(space)<>\"]+"
    )
    private static let trailing = Set(".,;:!?’'\"".utf16)
    private static let minimumLength = 4

    public static func links(in text: String) -> [LinkSpan] {
        let units = Array(text.utf16)
        return pattern.matches(in: text, range: NSRange(location: 0, length: units.count)).compactMap { match in
            let start = match.range.location
            var end = start + match.range.length
            while end > start, trims(units, start, end - 1) { end -= 1 }
            guard end - start >= minimumLength else { return nil }
            let raw = String(decoding: units[start..<end], as: UTF16.self)
            return LinkSpan(
                range: NSRange(location: start, length: end - start), url: raw.lowercased().hasPrefix("www.") ? "https://" + raw : raw
            )
        }
    }

    private static func trims(_ units: [UInt16], _ start: Int, _ index: Int) -> Bool {
        func closes(_ open: UInt16, _ close: UInt16) -> Bool {
            units[start..<index].count { $0 == open } <= units[start..<index].count { $0 == close }
        }
        return switch units[index] {
        case 0x29: closes(0x28, 0x29)
        case 0x5d: closes(0x5b, 0x5d)
        default: trailing.contains(units[index])
        }
    }
}

public struct LinkPreview: Codable, Equatable, Sendable {
    public static let maximumPage = 512 * 1024
    public static let timeLimit = Duration.seconds(10)

    public let url: String
    public let title: String
    public let description: String

    public init?(url: String, page: Data) {
        let html = Data(page.prefix(Self.maximumPage)).lossyText
        func find(_ pattern: String) -> String? {
            guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = expression.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let range = Range(match.range(at: 1), in: html)
            else { return nil }
            return KotlinText.trimmed(String(html[range]))
        }
        func meta(_ property: String) -> String {
            "<meta[^>]+property=[\"']\(property)[\"'][^>]+content=[\"']([^\"']*)[\"']"
        }
        let title = KotlinText.taking(200, of: (find(meta("og:title")) ?? find("<title[^>]*>([^<]*)</title>") ?? "").utf16)
        guard !title.isEmpty else { return nil }
        self.url = url
        self.title = title
        description = KotlinText.taking(300, of: (find(meta("og:description")) ?? "").utf16)
    }
}

public protocol LinkPreviewLoader: Sendable {
    func page(at url: URL) async throws -> (contents: Data, contentType: String)
}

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
            let end = trimmedEnd(units, start, start + match.range.length)
            guard end - start >= minimumLength else { return nil }
            let raw = String(decoding: units[start..<end], as: UTF16.self)
            return LinkSpan(
                range: NSRange(location: start, length: end - start), url: raw.lowercased().hasPrefix("www.") ? "https://" + raw : raw
            )
        }
    }

    private static func trimmedEnd(_ units: [UInt16], _ start: Int, _ limit: Int) -> Int {
        units.withUnsafeBufferPointer { units in
            var end = limit, rounds = 0, squares = 0, position = start
            while position < limit {
                let unit = units[position]
                if unit == 0x28 { rounds += 1 } else if unit == 0x29 { rounds -= 1 }
                if unit == 0x5b { squares += 1 } else if unit == 0x5d { squares -= 1 }
                position += 1
            }
            while end > start {
                let last = units[end - 1]
                if last == 0x29 {
                    guard rounds < 0 else { return end }
                    rounds += 1
                } else if last == 0x5d {
                    guard squares < 0 else { return end }
                    squares += 1
                } else if !trailing.contains(last) {
                    return end
                }
                end -= 1
            }
            return end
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
        let markup = PageMarkup(Data(page.prefix(Self.maximumPage)).lossyText)
        let title = KotlinText.taking(200, of: KotlinText.trimmed(markup.meta("og:title") ?? markup.title ?? "").utf16)
        guard !title.isEmpty else { return nil }
        self.url = url
        self.title = title
        description = KotlinText.taking(300, of: KotlinText.trimmed(markup.meta("og:description") ?? "").utf16)
    }
}

public protocol LinkPreviewLoader: Sendable {
    func page(at url: URL) async throws -> (contents: Data, contentType: String)
}

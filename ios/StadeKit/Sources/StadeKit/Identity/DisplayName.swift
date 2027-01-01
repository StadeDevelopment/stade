import Foundation

public enum DisplayName {
    public static let maximumLength = 64

    public static func sanitize(_ value: String) -> String { sanitize(value, limit: maximumLength) }

    static func sanitize(_ value: String, limit: Int, keepsLines: Bool = false) -> String {
        let safe = KotlinText.trimmed(value.utf16.filter { keepsLines && $0 == 0x0a || !isUnsafe($0) })
        var kept = Array(safe.prefix(limit))
        if let last = kept.last, UTF16.isLeadSurrogate(last) { kept.removeLast() }
        return String(decoding: kept, as: UTF16.self)
    }

    private static func isUnsafe(_ unit: UInt16) -> Bool {
        switch unit {
        case 0..<0x20, 0x7f...0x9f, 0x200b...0x200f, 0x202a...0x202e, 0x2066...0x2069, 0xfeff: true
        default: false
        }
    }
}

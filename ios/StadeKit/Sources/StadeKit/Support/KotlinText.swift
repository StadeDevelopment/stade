import Foundation

enum KotlinText {
    static func isWhitespace(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x09...0x0d, 0x1c...0x20, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000: true
        default: false
        }
    }

    static func isControl(_ unit: UInt16) -> Bool {
        unit <= 0x1f || (0x7f...0x9f).contains(unit)
    }

    static func trimmed(_ units: [UInt16]) -> [UInt16] {
        guard let first = units.firstIndex(where: { !isWhitespace($0) }),
              let last = units.lastIndex(where: { !isWhitespace($0) })
        else { return [] }
        return Array(units[first...last])
    }

    static func trimmed(_ text: String) -> String {
        String(decoding: trimmed(Array(text.utf16)), as: UTF16.self)
    }

    static func contains(_ text: String, _ wanted: String) -> Bool {
        let wanted = folded(wanted), text = folded(text)
        guard let first = wanted.first else { return true }
        guard text.count >= wanted.count else { return false }
        return (0...text.count - wanted.count).contains { start in
            text[start] == first && text[start..<start + wanted.count].elementsEqual(wanted)
        }
    }

    private static func folded(_ text: String) -> [UInt16] {
        text.utf16.map { unit in
            if unit < 0x80 { return (0x41...0x5a).contains(unit) ? unit + 0x20 : unit }
            guard let scalar = Unicode.Scalar(unit) else { return unit }
            let upper = scalar.properties.uppercaseMapping.unicodeScalars
            let raised = upper.count == 1 ? upper.first ?? scalar : scalar
            return raised.properties.lowercaseMapping.utf16.first ?? unit
        }
    }

    static func sameBytes(_ left: String, _ right: String) -> Bool {
        left.utf8.elementsEqual(right.utf8)
    }

    static func distinct(_ values: [String]) -> [String] {
        var seen = Set<[UInt8]>()
        return values.filter { seen.insert(Array($0.utf8)).inserted }
    }

    static func hasPrefix(_ text: String, _ prefix: String) -> Bool {
        text.utf8.starts(with: prefix.utf8)
    }

    static func dropping(_ prefix: String, from text: String) -> String {
        String(decoding: text.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
    }

    static func cut(_ text: String, at unit: UInt8) -> (String, String)? {
        let units = text.utf8
        guard let index = units.firstIndex(of: unit) else { return nil }
        return (String(decoding: units[..<index], as: UTF8.self), String(decoding: units[units.index(after: index)...], as: UTF8.self))
    }

    static func split(_ text: String, at unit: UInt8, limit: Int = Int.max) -> [String] {
        text.utf8.split(separator: unit, maxSplits: limit - 1, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }
}

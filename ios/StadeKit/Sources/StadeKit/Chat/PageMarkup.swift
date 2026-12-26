import Foundation

struct PageMarkup {
    private static let quotes: Set<UInt16> = [0x22, 0x27]
    private let units: [UInt16]
    private let lowered: [UInt16]

    init(_ page: String) {
        units = Array(page.utf16)
        lowered = units.map { (0x41...0x5a).contains($0) ? $0 + 0x20 : $0 }
    }

    var title: String? {
        let opening = Array("<title".utf16), closing = Array("</title>".utf16)
        var position = 0
        while let start = find(opening, from: position, to: lowered.count) {
            guard let tagEnd = lowered[(start + opening.count)...].firstIndex(of: 0x3e),
                  let textEnd = lowered[tagEnd...].firstIndex(of: 0x3c)
            else { return nil }
            if matches(closing, at: textEnd) { return String(decoding: units[(tagEnd + 1)..<textEnd], as: UTF16.self) }
            position = textEnd
        }
        return nil
    }

    func meta(_ property: String) -> String? {
        let opening = Array("<meta".utf16), names = [Array("property=\"\(property)".utf16), Array("property='\(property)".utf16)]
        var start = find(opening, from: 0, to: lowered.count)
        while let tag = start {
            let body = tag + opening.count
            let next = find(opening, from: body, to: lowered.count)
            let limit = lowered[body..<(next ?? lowered.count)].firstIndex(of: 0x3e) ?? next ?? lowered.count
            if let value = content(in: body..<limit, after: names) { return value }
            start = next
        }
        return nil
    }

    private func content(in tag: Range<Int>, after names: [[UInt16]]) -> String? {
        let marker = Array("content=".utf16)
        var named: Int?
        var found: Int?
        for position in tag.dropFirst() where lowered[position] == 0x70 || lowered[position] == 0x63 {
            if named == nil, let name = names.first(where: { matches($0, at: position) }) {
                let end = position + name.count
                if end < tag.upperBound, Self.quotes.contains(lowered[end]) { named = end + 1 }
            } else if let named, position > named, matches(marker, at: position) {
                let quote = position + marker.count
                guard quote < tag.upperBound, Self.quotes.contains(lowered[quote]) else { continue }
                found = quote + 1
            }
        }
        guard let start = found, let end = units[start...].firstIndex(where: Self.quotes.contains) else { return nil }
        return String(decoding: units[start..<end], as: UTF16.self)
    }

    private func find(_ wanted: [UInt16], from start: Int, to end: Int) -> Int? {
        let first = wanted[0]
        var position = start
        while position < end {
            if lowered[position] == first, matches(wanted, at: position) { return position }
            position += 1
        }
        return nil
    }

    private func matches(_ wanted: [UInt16], at position: Int) -> Bool {
        guard position + wanted.count <= lowered.count else { return false }
        for offset in wanted.indices where lowered[position + offset] != wanted[offset] { return false }
        return true
    }
}

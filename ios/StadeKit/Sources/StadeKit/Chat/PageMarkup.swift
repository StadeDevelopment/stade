import Foundation

struct PageMarkup {
    private static let quotes: [UInt8] = [0x22, 0x27]
    private let bytes: [UInt8]
    private let lastQuote: Int?

    init(_ page: String) {
        bytes = Array(page.utf8)
        lastQuote = bytes.withUnsafeBytes { contents in
            Self.quotes.compactMap { quote in
                contents.lastIndex(of: quote)
            }.max()
        }
    }

    var title: String? {
        let opening = Array("<title".utf8), closing = Array("</title>".utf8)
        var position = 0
        while let start = find(opening, from: position) {
            guard let tagEnd = index(of: 0x3e, from: start + opening.count), let textEnd = index(of: 0x3c, from: tagEnd) else { return nil }
            if matches(closing, at: textEnd) { return String(decoding: bytes[(tagEnd + 1)..<textEnd], as: UTF8.self) }
            position = textEnd
        }
        return nil
    }

    func meta(_ property: String) -> String? {
        let opening = Array("<meta".utf8), name = Array(property.utf8)
        var start = find(opening, from: 0)
        while let tag = start {
            let body = tag + opening.count
            let limit = index(of: 0x3e, from: body) ?? bytes.count
            if let value = content(in: body..<limit, named: name) { return value }
            start = find(opening, from: limit)
        }
        return nil
    }

    private func content(in tag: Range<Int>, named name: [UInt8]) -> String? {
        guard let lastQuote else { return nil }
        let property = Array("property".utf8), content = Array("content".utf8)
        var named: Int?
        var found: Int?
        var position = tag.lowerBound
        while let sign = index(of: 0x3d, from: position), sign < tag.upperBound {
            position = sign + 1
            guard position < tag.upperBound, Self.quotes.contains(bytes[position]) else { continue }
            if let named {
                if sign - content.count > named, position < lastQuote, matches(content, at: sign - content.count) { found = position + 1 }
            } else {
                let end = position + 1 + name.count
                guard end < tag.upperBound, Self.quotes.contains(bytes[end]), sign - property.count > tag.lowerBound,
                      matches(property, at: sign - property.count), matches(name, at: position + 1)
                else { continue }
                named = end + 1
            }
        }
        guard let start = found, let end = Self.quotes.compactMap({ index(of: $0, from: start) }).min() else { return nil }
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }

    private func find(_ wanted: [UInt8], from start: Int) -> Int? {
        var position = start
        while let candidate = index(of: wanted[0], from: position) {
            if matches(wanted, at: candidate) { return candidate }
            position = candidate + 1
        }
        return nil
    }

    private func index(of byte: UInt8, from start: Int) -> Int? {
        guard start < bytes.count else { return nil }
        return bytes.withUnsafeBytes { contents in
            memchr(contents.baseAddress! + start, Int32(byte), contents.count - start).map { UnsafeRawPointer($0) - contents.baseAddress! }
        }
    }

    private func matches(_ wanted: [UInt8], at position: Int) -> Bool {
        guard position >= 0, position + wanted.count <= bytes.count else { return false }
        for offset in wanted.indices {
            let byte = bytes[position + offset]
            guard ((0x41...0x5a).contains(byte) ? byte + 0x20 : byte) == wanted[offset] else { return false }
        }
        return true
    }
}

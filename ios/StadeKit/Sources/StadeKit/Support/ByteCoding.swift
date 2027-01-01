import Foundation

extension FixedWidthInteger {
    var bigEndianData: Data { withUnsafeBytes(of: bigEndian) { Data($0) } }
}

extension Data {
    func unsignedInteger(at offset: Int, length: Int) -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<length { value = value << 8 | UInt64(self[startIndex + offset + index]) }
        return value
    }

    func slice(_ offset: Int, _ length: Int) -> Data {
        Data(self[(startIndex + offset)..<(startIndex + offset + length)])
    }

    func from(_ offset: Int) -> Data { Data(dropFirst(offset)) }

    var lossyText: String { String(decoding: self, as: UTF8.self) }

    static func concatenating(_ parts: Data...) -> Data {
        var output = Data(capacity: parts.reduce(0) { $0 + $1.count })
        for part in parts { output.append(part) }
        return output
    }

    func precedes(_ other: Data) -> Bool { lexicographicallyPrecedes(other) }
}

struct ByteReader {
    private let bytes: Data
    private(set) var offset = 0

    init(_ bytes: Data) { self.bytes = Data(bytes) }

    var remaining: Int { bytes.count - offset }

    mutating func take(_ length: Int) -> Data? {
        guard length >= 0, length <= remaining else { return nil }
        defer { offset += length }
        return bytes.slice(offset, length)
    }

    mutating func unsignedInteger(length: Int) -> Int? {
        guard let field = take(length) else { return nil }
        return Int(field.unsignedInteger(at: 0, length: length))
    }
}

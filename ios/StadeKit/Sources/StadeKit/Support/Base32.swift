import Foundation

enum Base32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)

    static func encode(_ data: Data) -> String {
        var output = [UInt8]()
        output.reserveCapacity((data.count * 8 + 4) / 5)
        var buffer: UInt32 = 0
        var bits = 0
        for byte in data {
            buffer = buffer << 8 | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                output.append(alphabet[Int(buffer >> UInt32(bits) & 0x1f)])
            }
            buffer &= (1 << UInt32(bits)) - 1
        }
        if bits > 0 { output.append(alphabet[Int(buffer << UInt32(5 - bits) & 0x1f)]) }
        return String(decoding: output, as: UTF8.self)
    }

    static func decodeIgnoringForeignCharacters(_ units: some Sequence<UInt8>) -> Data {
        var output = Data()
        var buffer: UInt32 = 0
        var bits = 0
        for unit in units {
            let value: UInt8
            switch unit {
            case 0x41...0x5a: value = unit - 0x41
            case 0x32...0x37: value = unit - 0x32 + 26
            default: continue
            }
            buffer = buffer << 5 | UInt32(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                output.append(UInt8(buffer >> UInt32(bits) & 0xff))
                buffer &= (1 << UInt32(bits)) - 1
            }
        }
        return output
    }

    static func decodeStrictly(_ text: String) -> Data? {
        var units = [UInt8]()
        for unit in text.uppercased().utf16 where unit != 0x3d && !KotlinText.isWhitespace(unit) {
            guard let byte = UInt8(exactly: unit), alphabet.contains(byte) else { return nil }
            units.append(byte)
        }
        return decodeIgnoringForeignCharacters(units)
    }
}

import Foundation
import StadeCrypto

struct KotlinJSON {
    private var fields = [String]()

    var data: Data { Data(("{" + fields.joined(separator: ",") + "}").utf8) }

    mutating func add(_ name: String, raw value: String) {
        fields.append("\"" + name + "\":" + value)
    }

    mutating func add(_ name: String, _ value: String) { add(name, raw: Self.quoted(value)) }
    mutating func add(_ name: String, _ value: Int) { add(name, raw: String(value)) }
    mutating func add(_ name: String, _ value: Int64) { add(name, raw: String(value)) }
    mutating func add(_ name: String, _ value: Bool) { add(name, raw: value ? "true" : "false") }

    mutating func add(_ name: String, signedBytes value: Data) {
        add(name, raw: "[" + value.map { String(Int8(bitPattern: $0)) }.joined(separator: ",") + "]")
    }

    mutating func add(_ name: String, base64 value: Data?) {
        add(name, raw: value.map { "\"" + $0.base64EncodedString() + "\"" } ?? "null")
    }

    static func quoted(_ text: String) -> String {
        var output = "\""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x22: output += "\\\""
            case 0x5c: output += "\\\\"
            case 0x08: output += "\\b"
            case 0x09: output += "\\t"
            case 0x0a: output += "\\n"
            case 0x0c: output += "\\f"
            case 0x0d: output += "\\r"
            case 0..<0x20: output += "\\u00" + Data([UInt8(scalar.value)]).hexadecimal
            default: output.unicodeScalars.append(scalar)
            }
        }
        return output + "\""
    }

    static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) -> Value? {
        try? JSONDecoder().decode(type, from: Data(data.lossyText.utf8))
    }
}

extension KeyedDecodingContainer {
    func signedBytes(_ key: Key) throws -> Data {
        Data(try decode([Int8].self, forKey: key).map { UInt8(bitPattern: $0) })
    }

    func signedBytesIfPresent(_ key: Key) throws -> Data? {
        contains(key) ? try signedBytes(key) : nil
    }
}

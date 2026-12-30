import CoreGraphics
import CoreImage
import Foundation

public struct MoneroPayment: Equatable, Sendable {
    public let address: String
    public let amount: String?
    public let description: String?
    public let recipient: String?

    private static let uriPattern = try! NSRegularExpression(
        pattern: "[mM][oO][nN][eE][rR][oO]:([1-9A-Za-z]{95}(?:[1-9A-Za-z]{11})?)(\\?[^ \\t\\n\\x{0B}\\f\\r]*)?"
    )
    private static let addressPattern = try! NSRegularExpression(
        pattern: "\\b[48][1-9A-HJ-NP-Za-km-z]{94}(?:[1-9A-HJ-NP-Za-km-z]{11})?\\b"
    )

    public init?(in text: String) {
        let whole = NSRange(text.startIndex..., in: text)
        guard let match = Self.uriPattern.firstMatch(in: text, range: whole) else {
            guard let match = Self.addressPattern.firstMatch(in: text, range: whole), let range = Range(match.range, in: text) else { return nil }
            address = String(text[range])
            amount = nil
            description = nil
            recipient = nil
            return
        }
        guard let range = Range(match.range(at: 1), in: text) else { return nil }
        address = String(text[range])
        var fields = [String: String]()
        let query = Range(match.range(at: 2), in: text).map { text[$0].dropFirst() } ?? ""
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            fields[String(parts[0])] = parts.count > 1 ? Self.decoded(parts[1]) : ""
        }
        func value(_ key: String) -> String? { fields[key].flatMap { KotlinText.trimmed($0).isEmpty ? nil : $0 } }
        amount = value("tx_amount")
        description = value("tx_description")
        recipient = value("recipient_name")
    }

    public var uri: String {
        let fields = [
            amount.map { "tx_amount=" + $0 }, recipient.map { "recipient_name=" + Self.encoded($0) },
            description.map { "tx_description=" + Self.encoded($0) }
        ].compactMap(\.self)
        return "monero:" + address + (fields.isEmpty ? "" : "?" + fields.joined(separator: "&"))
    }

    public var code: CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(uri.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        return CIContext(options: [.useSoftwareRenderer: true]).createCGImage(output, from: output.extent.insetBy(dx: 1, dy: 1))
    }

    private static func encoded(_ text: String) -> String {
        text.utf8.map { byte in
            switch byte {
            case 0x30...0x39, 0x41...0x5a, 0x61...0x7a, 0x2d, 0x2e, 0x5f, 0x7e: String(UnicodeScalar(byte))
            default: String(format: "%%%02X", byte)
            }
        }.joined()
    }

    private static func decoded(_ text: Substring) -> String {
        let source = Array(text.utf8)
        var output = [UInt8]()
        var index = 0
        while index < source.count {
            if source[index] == 0x25, index + 2 < source.count,
               let value = UInt8(String(decoding: source[(index + 1)...(index + 2)], as: UTF8.self), radix: 16) {
                output.append(value)
                index += 3
            } else {
                output.append(source[index] == 0x2b ? 0x20 : source[index])
                index += 1
            }
        }
        return String(decoding: output, as: UTF8.self)
    }
}

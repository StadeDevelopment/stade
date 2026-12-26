import Foundation
import StadeCrypto

public enum StadeID {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf16)
    private static let prefix = "STADE-"
    private static let payloadLength = 12

    public static func derive(signingKey: Data, dsaKey: Data) throws -> String {
        let digest = try CoreCrypto.blake2b256(.concatenating(Data("stade-id-v1\0".utf8), signingKey, dsaKey))
        let leading = digest.unsignedInteger(at: 0, length: 8)
        let characters = (1...payloadLength).map { alphabet[Int(leading >> UInt64(64 - 5 * $0) & 0x1f)] }
        return grouped(characters)
    }

    public static func normalize(_ input: String) -> String {
        var cleaned = [UInt16]()
        for unit in KotlinText.trimmed(input).uppercased().utf16 {
            switch unit {
            case 0x4f: cleaned.append(0x30)
            case 0x49, 0x4c: cleaned.append(0x31)
            case 0x20, 0x2d, 0x5f: break
            default: cleaned.append(unit)
            }
        }
        let marker = Array("STADE".utf16)
        let payload = cleaned.starts(with: marker) ? Array(cleaned.dropFirst(marker.count)) : cleaned
        guard payload.count >= payloadLength else { return String(decoding: cleaned, as: UTF16.self) }
        return grouped(Array(payload.suffix(payloadLength)))
    }

    public static func isValid(_ input: String) -> Bool {
        let units = Array(normalize(input).utf16)
        guard units.count == prefix.utf16.count + payloadLength + 2, units.starts(with: prefix.utf16) else { return false }
        let payload = units.dropFirst(prefix.utf16.count).filter { $0 != 0x2d }
        return payload.count == payloadLength && payload.allSatisfy(alphabet.contains)
    }

    private static func grouped(_ characters: [UInt16]) -> String {
        prefix + stride(from: 0, to: payloadLength, by: 4)
            .map { String(decoding: characters[$0..<($0 + 4)], as: UTF16.self) }
            .joined(separator: "-")
    }
}

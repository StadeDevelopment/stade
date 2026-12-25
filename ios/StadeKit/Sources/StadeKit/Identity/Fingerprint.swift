import Foundation
import StadeCrypto

public enum Fingerprint {
    public static func text(of publicKey: Data) throws -> String {
        let digits = Array(try CoreCrypto.blake2b256(publicKey).prefix(16)).map { Data([$0]).hexadecimal }
        return stride(from: 0, to: digits.count, by: 2).map { digits[$0] + digits[$0 + 1] }.joined(separator: " ")
    }

    public static func safetyNumber(_ first: Data, _ second: Data) throws -> String {
        let digest = try CoreCrypto.blake2b256(first.precedes(second) ? first + second : second + first)
        let groups = (0..<12).map { index in
            let value = String(digest.unsignedInteger(at: index * 2, length: 2))
            return String(repeating: "0", count: 5 - value.count) + value
        }
        return stride(from: 0, to: 12, by: 4).map { groups[$0..<($0 + 4)].joined() }.joined(separator: " ")
    }
}

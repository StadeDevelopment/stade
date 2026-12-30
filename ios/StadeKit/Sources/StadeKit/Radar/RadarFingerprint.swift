import Foundation
import StadeCrypto

enum RadarFingerprint {
    static let rotation: Int64 = 15 * 60 * 1000

    static func slot(at time: Int64) -> Int64 { time / rotation }

    static func fixed(_ signingKey: Data) throws -> String { try short(.concatenating(Data("stade-radar-fp:".utf8), signingKey)) }

    static func rotating(_ signingKey: Data, slot: Int64) throws -> String {
        try short(.concatenating(Data("stade-radar-fp-rotating:\(slot):".utf8), signingKey))
    }

    static func recognised(_ signingKey: Data, slot: Int64) throws -> Set<String> {
        try Set([fixed(signingKey)] + (slot - 1...slot + 1).map { try rotating(signingKey, slot: $0) })
    }

    private static func short(_ input: Data) throws -> String {
        try CoreCrypto.blake2b256(input).prefix(RadarProtocol.fingerprintLength).hexadecimal
    }
}

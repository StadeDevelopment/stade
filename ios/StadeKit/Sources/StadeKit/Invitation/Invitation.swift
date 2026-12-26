import Foundation
import StadeCrypto

public enum InvitationFailure: Error, Equatable, Sendable {
    case missingPrefix(String)
    case stadeIDInstead
    case tooShort(expected: Int, actual: Int)
    case badMagic
    case badVersion(Int)
    case badNickname(Int)
    case badAddresses(Int)
    case classicalSignature
    case postQuantumSignature
    case trailingBytes(Int)
}

public struct Invitation: Equatable, Sendable {
    public let stadeID: String
    public let nickname: String
    public let identity: PublicIdentity
    public let addresses: [String]

    private static let magic = Data("STD2".utf8)
    private static let version: UInt8 = 2
    private static let marker = "STADE2"
    private static let nicknameLimit = 1024
    private static let addressLimit = 64 * 1024
    private static let keyLength = PublicIdentity.signingLength + PublicIdentity.handshakeLength
        + PublicIdentity.kemLength + PublicIdentity.dsaLength
    private static let signatureLength = DualSignature.ed25519Length + DualSignature.dsaLength

    public static func create(owner: LocalIdentity, addresses: [String] = []) throws -> String {
        let joined = KotlinText.distinct(addresses.filter { !KotlinText.trimmed($0).isEmpty }).joined(separator: "\n")
        let nickname = Data(owner.nickname.utf8)
        let addressBytes = Data(joined.utf8)
        let keys = owner.publicIdentity
        guard nickname.count <= nicknameLimit, addressBytes.count <= Int(UInt16.max), keys.hasExpectedSizes else {
            throw CryptoFailure.invalidInput
        }
        var body = magic
        body.append(contentsOf: [version, 0])
        body.append(UInt16(nickname.count).bigEndianData)
        body.append(nickname)
        for key in [keys.signing, keys.handshake, keys.kem, keys.dsa] { body.append(key) }
        body.append(UInt16(addressBytes.count).bigEndianData)
        body.append(addressBytes)
        let signature = try owner.sign(body)
        return marker + "-" + Base32.encode(.concatenating(body, signature.ed25519, signature.dsa))
    }

    public static func parse(_ code: String) -> Result<Invitation, InvitationFailure> {
        let trimmed = KotlinText.trimmed(code).uppercased()
        if trimmed.wholeMatch(of: /STADE-[0-9A-Z]{4}-[0-9A-Z]{4}-[0-9A-Z]{4}/) != nil { return .failure(.stadeIDInstead) }
        return parseIgnoringPunctuation(code)
    }

    static func parseIgnoringPunctuation(_ code: String) -> Result<Invitation, InvitationFailure> {
        let stripped = code.utf8.compactMap { unit -> UInt8? in
            switch unit {
            case 0x30...0x39, 0x41...0x5a: unit
            case 0x61...0x7a: unit - 0x20
            default: nil
            }
        }
        guard stripped.starts(with: marker.utf8) else {
            return .failure(.missingPrefix(String(decoding: stripped.prefix(8), as: UTF8.self)))
        }
        return parse(raw: Base32.decodeIgnoringForeignCharacters(stripped.dropFirst(marker.utf8.count)))
    }

    private static func parse(raw: Data) -> Result<Invitation, InvitationFailure> {
        let minimum = 8 + keyLength + 2 + signatureLength
        guard raw.count >= minimum else { return .failure(.tooShort(expected: minimum, actual: raw.count)) }
        guard raw.prefix(4) == magic else { return .failure(.badMagic) }
        guard raw[4] == version else { return .failure(.badVersion(Int(raw[4]))) }
        var reader = ByteReader(raw)
        _ = reader.take(6)
        let nicknameLength = reader.unsignedInteger(length: 2) ?? 0
        guard nicknameLength <= nicknameLimit, let nickname = reader.take(nicknameLength) else {
            return .failure(.badNickname(nicknameLength))
        }
        guard reader.remaining >= keyLength + 2,
              let signing = reader.take(PublicIdentity.signingLength),
              let handshake = reader.take(PublicIdentity.handshakeLength),
              let kem = reader.take(PublicIdentity.kemLength),
              let dsa = reader.take(PublicIdentity.dsaLength),
              let addressLength = reader.unsignedInteger(length: 2)
        else { return .failure(.tooShort(expected: 8 + nicknameLength + keyLength + 2, actual: raw.count)) }
        guard addressLength <= addressLimit, let addresses = reader.take(addressLength) else {
            return .failure(.badAddresses(addressLength))
        }
        let signedLength = reader.offset
        guard let classical = reader.take(DualSignature.ed25519Length), let postQuantum = reader.take(DualSignature.dsaLength) else {
            return .failure(.tooShort(expected: signedLength + signatureLength, actual: raw.count))
        }
        guard reader.remaining == 0 else { return .failure(.trailingBytes(reader.remaining)) }

        let signed = raw.slice(0, signedLength)
        guard CoreCrypto.verifyEd25519(publicKey: signing, message: signed, signature: classical) else {
            return .failure(.classicalSignature)
        }
        guard CoreCrypto.verifyMLDSA65(publicKey: dsa, message: signed, signature: postQuantum),
              let stadeID = try? StadeID.derive(signingKey: signing, dsaKey: dsa)
        else { return .failure(.postQuantumSignature) }
        return .success(Invitation(
            stadeID: stadeID,
            nickname: nickname.lossyText,
            identity: PublicIdentity(signing: signing, handshake: handshake, kem: kem, dsa: dsa),
            addresses: addresses.lossyText.components(separatedBy: "\n").filter { !KotlinText.trimmed($0).isEmpty }
        ))
    }
}

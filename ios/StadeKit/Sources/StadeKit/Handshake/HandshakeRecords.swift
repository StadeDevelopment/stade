import Foundation
import StadeCrypto

public struct Hello: Equatable, Sendable {
    public static let currentProtocol = 5
    public static let currentWireProtocol = 2

    public var protocolVersion = Hello.currentProtocol
    public var stadeID: String
    public var nickname: String
    public var identity: PublicIdentity
    public var nonce: Data
    public var commitment = Data()
    public var addresses = [String]()
    public var requestsReAdd = false
    public var groupProtocol = 1
    public var wireProtocol = 1
    public var ephemeralKey: Data
    public var ephemeralKemKey: Data

    public init(owner: LocalIdentity, ephemeral: HandshakeEphemeral, nonce: Data) {
        stadeID = owner.id
        nickname = owner.nickname
        identity = owner.publicIdentity
        self.nonce = nonce
        ephemeralKey = ephemeral.agreement.publicKey
        ephemeralKemKey = ephemeral.kem.publicKey
    }

    public init?(json: Data) {
        guard let hello = KotlinJSON.decode(Hello.self, from: json) else { return nil }
        self = hello
    }

    public var json: Data {
        var output = KotlinJSON()
        output.add("protocolVersion", protocolVersion)
        output.add("stadeId", stadeID)
        output.add("nickname", nickname)
        output.add("signingPublicKey", signedBytes: identity.signing)
        output.add("handshakePublicKey", signedBytes: identity.handshake)
        output.add("mlkemPublicKey", signedBytes: identity.kem)
        output.add("mldsaPublicKey", signedBytes: identity.dsa)
        output.add("nonce", signedBytes: nonce)
        output.add("transcriptCommitment", signedBytes: commitment)
        if !addresses.isEmpty {
            output.add("addresses", raw: "[" + addresses.map(KotlinJSON.quoted).joined(separator: ",") + "]")
        }
        if requestsReAdd { output.add("reAddRequest", true) }
        if groupProtocol != 1 { output.add("groupProtocol", groupProtocol) }
        if wireProtocol != 1 { output.add("wireProtocol", wireProtocol) }
        if !ephemeralKey.isEmpty { output.add("ephemeralHandshakeKey", signedBytes: ephemeralKey) }
        if !ephemeralKemKey.isEmpty { output.add("ephemeralMlKemKey", signedBytes: ephemeralKemKey) }
        return output.data
    }

    public func transcriptCommitment() throws -> Data {
        var body = Data("stade-tc-v4".utf8)
        body.append(Self.integer(protocolVersion))
        for key in [identity.signing, identity.handshake, identity.kem, identity.dsa, ephemeralKey, ephemeralKemKey] {
            body.append(key)
        }
        body.append(Self.prefixed(nickname))
        body.append(Self.integer(addresses.count))
        for address in addresses { body.append(Self.prefixed(address)) }
        body.append(requestsReAdd ? 1 : 0)
        body.append(Self.integer(groupProtocol))
        body.append(Self.integer(wireProtocol))
        return try CoreCrypto.blake2b256(body)
    }

    private static func integer(_ value: Int) -> Data { Int32(truncatingIfNeeded: value).bigEndianData }
    private static func prefixed(_ text: String) -> Data { integer(text.utf8.count) + Data(text.utf8) }
}

extension Hello: Decodable {
    private enum CodingKeys: String, CodingKey {
        case protocolVersion, stadeId, nickname, signingPublicKey, handshakePublicKey, mlkemPublicKey, mldsaPublicKey
        case nonce, transcriptCommitment, addresses, reAddRequest, groupProtocol, wireProtocol
        case ephemeralHandshakeKey, ephemeralMlKemKey
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = Int(try fields.decode(Int32.self, forKey: .protocolVersion))
        stadeID = try fields.decode(String.self, forKey: .stadeId)
        nickname = try fields.decode(String.self, forKey: .nickname)
        identity = PublicIdentity(
            signing: try fields.signedBytes(.signingPublicKey),
            handshake: try fields.signedBytes(.handshakePublicKey),
            kem: try fields.signedBytes(.mlkemPublicKey),
            dsa: try fields.signedBytes(.mldsaPublicKey)
        )
        nonce = try fields.signedBytes(.nonce)
        commitment = try fields.signedBytes(.transcriptCommitment)
        addresses = try fields.decodeIfPresent([String].self, forKey: .addresses) ?? []
        requestsReAdd = try fields.decodeIfPresent(Bool.self, forKey: .reAddRequest) ?? false
        groupProtocol = Int(try fields.decodeIfPresent(Int32.self, forKey: .groupProtocol) ?? 1)
        wireProtocol = Int(try fields.decodeIfPresent(Int32.self, forKey: .wireProtocol) ?? 1)
        ephemeralKey = try fields.signedBytesIfPresent(.ephemeralHandshakeKey) ?? Data()
        ephemeralKemKey = try fields.signedBytesIfPresent(.ephemeralMlKemKey) ?? Data()
    }
}

public struct Authentication: Equatable, Sendable {
    public let stadeID: String
    public let signature: DualSignature
    public let isStadiumJoin: Bool
    public let lacksContact: Bool

    public init(stadeID: String, signature: DualSignature, isStadiumJoin: Bool = false, lacksContact: Bool) {
        self.stadeID = stadeID
        self.signature = signature
        self.isStadiumJoin = isStadiumJoin
        self.lacksContact = lacksContact
    }

    public init?(json: Data) {
        guard let value = KotlinJSON.decode(Authentication.self, from: json) else { return nil }
        self = value
    }

    public var json: Data {
        var output = KotlinJSON()
        output.add("stadeId", stadeID)
        output.add("edSignature", signedBytes: signature.ed25519)
        output.add("mldsaSignature", signedBytes: signature.dsa)
        if isStadiumJoin { output.add("isStadiumJoin", true) }
        if lacksContact { output.add("noExistingContact", true) }
        return output.data
    }

    public static func message(
        nonce: Data, signer: Data, peer: Data, isStadiumJoin: Bool, lacksContact: Bool, linkBinding: Data?
    ) -> Data {
        .concatenating(
            Data("stade-auth-v4".utf8), nonce, signer, peer,
            Data([isStadiumJoin ? 1 : 0, lacksContact ? 1 : 0]),
            linkBinding.map { Data("stade-lan-auth-v2".utf8) + $0 } ?? Data()
        )
    }
}

extension Authentication: Decodable {
    private enum CodingKeys: String, CodingKey {
        case stadeId, edSignature, mldsaSignature, isStadiumJoin, noExistingContact
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        stadeID = try fields.decode(String.self, forKey: .stadeId)
        signature = DualSignature(
            ed25519: try fields.signedBytes(.edSignature),
            dsa: try fields.signedBytes(.mldsaSignature)
        )
        isStadiumJoin = try fields.decodeIfPresent(Bool.self, forKey: .isStadiumJoin) ?? false
        lacksContact = try fields.decodeIfPresent(Bool.self, forKey: .noExistingContact) ?? false
    }
}

public struct KemOffer: Equatable, Sendable, Decodable {
    public let ciphertext: Data

    public init(ciphertext: Data) { self.ciphertext = ciphertext }

    public init?(json: Data) {
        guard let value = KotlinJSON.decode(KemOffer.self, from: json) else { return nil }
        self = value
    }

    public init(from decoder: any Decoder) throws {
        ciphertext = try decoder.container(keyedBy: CodingKeys.self).signedBytes(.ciphertext)
    }

    private enum CodingKeys: String, CodingKey { case ciphertext }

    public var json: Data {
        var output = KotlinJSON()
        output.add("ciphertext", signedBytes: ciphertext)
        return output.data
    }
}

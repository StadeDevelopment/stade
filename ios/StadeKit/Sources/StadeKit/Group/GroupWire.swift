import Foundation
import StadeCrypto

enum GroupWire {
    static let protocolVersion = 3
    static let frame = "\u{2}GRP2:"
    static let roster = "\u{2}GRPX:"
    static let legacyMessage = "\u{2}GRP1:"
    static let join = "\u{2}GRPJ:"
    static let welcome = "\u{2}GRPW:"
    static let invite = "\u{2}GRPI:"
    static let legacyKick = "\u{2}GRPK:"
    static let legacyLeave = "\u{2}GRPL:"
    static let legacyReaction = "GRPR:"
    static let promotion = "CTUP:"

    static func supported(_ advertised: Int) -> Int { min(max(advertised, 1), protocolVersion) }
}

enum GroupPayload: Equatable {
    case reaction(ControlBody)
    case leave
    case kick(String)
    case receipt(String)
    case message(String)
    case malformed

    private static let reactionPrefix = "\u{2}R:"
    private static let leaveBody = "\u{2}L:"
    private static let kickPrefix = "\u{2}K:"
    private static let receiptPrefix = "\u{2}D:"

    init(_ payload: String) {
        if KotlinText.hasPrefix(payload, Self.reactionPrefix) {
            let control = ControlBody(KotlinText.dropping(Self.reactionPrefix, from: payload))
            if let control, case .reaction = control { self = .reaction(control) } else { self = .malformed }
        } else if KotlinText.hasPrefix(payload, Self.receiptPrefix) {
            let target = KotlinText.dropping(Self.receiptPrefix, from: payload)
            self = target.isEmpty ? .malformed : .receipt(target)
        } else if KotlinText.hasPrefix(payload, Self.kickPrefix) {
            self = .kick(KotlinText.dropping(Self.kickPrefix, from: payload))
        } else if KotlinText.sameBytes(payload, Self.leaveBody) {
            self = .leave
        } else {
            self = .message(payload)
        }
    }

    var encoded: String {
        switch self {
        case .reaction(let control): Self.reactionPrefix + control.encoded
        case .leave: Self.leaveBody
        case .kick(let member): Self.kickPrefix + member
        case .receipt(let message): Self.receiptPrefix + message
        case .message(let body): body
        case .malformed: ""
        }
    }

    func legacyBody(groupID: String, senderID: String) -> String? {
        switch self {
        case .reaction(let control): GroupWire.legacyReaction + groupID + ":" + control.encoded
        case .leave: GroupWire.legacyLeave + groupID
        case .kick(let member): GroupWire.legacyKick + groupID + ":" + member
        case .message(let body): GroupWire.legacyMessage + groupID + ":" + senderID + "\n" + body
        case .receipt, .malformed: nil
        }
    }
}

struct GroupFrame: Equatable {
    private static let context = "stade-grp-v2\0"

    let groupID: String
    let senderID: String
    let messageID: String
    let timestamp: Int64
    let needsRelay: [String]
    var signature = Data()
    var postQuantumSignature: Data?
    let payload: String

    static func signed(
        by owner: LocalIdentity, groupID: String, messageID: String, timestamp: Int64, needsRelay: [String], payload: String
    ) throws -> GroupFrame {
        var frame = GroupFrame(
            groupID: groupID, senderID: owner.id, messageID: messageID, timestamp: timestamp, needsRelay: needsRelay, payload: payload
        )
        let material = frame.signingMaterial
        frame.signature = try CoreCrypto.signEd25519(privateKey: owner.signing.privateKey, message: material)
        if !needsRelay.isEmpty {
            frame.postQuantumSignature = try CoreCrypto.signMLDSA65(
                privateKey: owner.dsa.privateKey, publicKey: owner.dsa.publicKey, message: material
            )
        }
        return frame
    }

    var signingMaterial: Data {
        Data((Self.context + [groupID, senderID, messageID, String(timestamp), needsRelay.joined(separator: ","), payload]
            .joined(separator: "\0")).utf8)
    }

    var encoded: String {
        GroupWire.frame + [
            groupID, senderID, messageID, String(timestamp), needsRelay.joined(separator: ","),
            signature.base64EncodedString(), postQuantumSignature?.base64EncodedString() ?? ""
        ].joined(separator: ":") + "\n" + payload
    }

    func isVerified(signingKey: Data, dsaKey: Data, requiresPostQuantum: Bool) -> Bool {
        guard let derived = try? StadeID.derive(signingKey: signingKey, dsaKey: dsaKey), KotlinText.sameBytes(derived, senderID)
        else { return false }
        let material = signingMaterial
        guard CoreCrypto.verifyEd25519(publicKey: signingKey, message: material, signature: signature) else { return false }
        guard let postQuantumSignature else { return !requiresPostQuantum }
        return CoreCrypto.verifyMLDSA65(publicKey: dsaKey, message: material, signature: postQuantumSignature)
    }
}

extension GroupFrame {
    init?(_ body: String) {
        guard KotlinText.hasPrefix(body, GroupWire.frame),
              let (header, payload) = KotlinText.cut(KotlinText.dropping(GroupWire.frame, from: body), at: 0x0a)
        else { return nil }
        let parts = KotlinText.split(header, at: 0x3a)
        guard parts.count == 7, !parts[0].isEmpty, !parts[1].isEmpty, !parts[2].isEmpty,
              let timestamp = Int64(parts[3]), let signature = StrictBase64.decode(parts[5])
        else { return nil }
        if !parts[6].isEmpty {
            guard let decoded = StrictBase64.decode(parts[6]) else { return nil }
            postQuantumSignature = decoded
        }
        groupID = parts[0]
        senderID = parts[1]
        messageID = parts[2]
        self.timestamp = timestamp
        needsRelay = KotlinText.split(parts[4], at: 0x2c).filter { !KotlinText.trimmed($0).isEmpty }
        self.signature = signature
        self.payload = payload
    }
}

struct GroupRoster: Equatable {
    struct Entry: Equatable {
        let memberID: String
        let nickname: String
        let signing: Data
        let dsa: Data

        var isAuthentic: Bool {
            guard let derived = try? StadeID.derive(signingKey: signing, dsaKey: dsa) else { return false }
            return KotlinText.sameBytes(derived, memberID)
        }
    }

    static let nameLimit = 120
    static let maximumEpoch = Int64.max / 2
    private static let separator = "\u{1}"

    let groupID: String
    let epoch: Int64
    let name: String
    let entries: [Entry]
    var signature = Data()
    var postQuantumSignature = Data()

    static func epoch(_ epoch: Int64, raisedBy count: Int) -> Int64 { min(epoch, maximumEpoch - Int64(count)) + Int64(count) }

    static func sanitize(_ name: String) -> String { DisplayName.sanitize(name, limit: nameLimit) }

    static func signed(by owner: LocalIdentity, groupID: String, epoch: Int64, name: String, entries: [Entry]) throws -> GroupRoster {
        var roster = GroupRoster(groupID: groupID, epoch: epoch, name: sanitize(name), entries: entries)
        let material = roster.signingMaterial
        roster.signature = try CoreCrypto.signEd25519(privateKey: owner.signing.privateKey, message: material)
        roster.postQuantumSignature = try CoreCrypto.signMLDSA65(
            privateKey: owner.dsa.privateKey, publicKey: owner.dsa.publicKey, message: material
        )
        return roster
    }

    var signingMaterial: Data {
        let members = entries.map(\.memberID).sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }.joined(separator: ",")
        return Data("stade-roster-v1|\(groupID)|\(epoch)|\(members)".utf8)
    }

    var encoded: String {
        let header = [groupID, String(epoch), signature.base64EncodedString(), postQuantumSignature.base64EncodedString(), name]
        let lines = entries.map {
            [$0.memberID, Self.sanitize($0.nickname), $0.signing.base64EncodedString(), $0.dsa.base64EncodedString()]
                .joined(separator: Self.separator)
        }
        return GroupWire.roster + header.joined(separator: ":") + "\n" + lines.joined(separator: "\n")
    }

    func isVerified(creatorID: String) -> Bool {
        guard let creator = entries.first(where: { KotlinText.sameBytes($0.memberID, creatorID) }), creator.isAuthentic else { return false }
        let material = signingMaterial
        return CoreCrypto.verifyEd25519(publicKey: creator.signing, message: material, signature: signature)
            && CoreCrypto.verifyMLDSA65(publicKey: creator.dsa, message: material, signature: postQuantumSignature)
    }
}

extension GroupRoster {
    init?(_ body: String) {
        guard KotlinText.hasPrefix(body, GroupWire.roster) else { return nil }
        let stripped = KotlinText.dropping(GroupWire.roster, from: body)
        let (header, rest) = KotlinText.cut(stripped, at: 0x0a) ?? (stripped, "")
        let parts = KotlinText.split(header, at: 0x3a, limit: 5)
        guard parts.count == 5, let epoch = Int64(parts[1]), (0...Self.maximumEpoch).contains(epoch),
              let classical = StrictBase64.decode(parts[2]), let postQuantum = StrictBase64.decode(parts[3])
        else { return nil }
        var entries = [Entry]()
        for line in KotlinText.split(rest, at: 0x0a) where !KotlinText.trimmed(line).isEmpty {
            let fields = KotlinText.split(line, at: 0x01)
            guard fields.count == 4, StadeID.isValid(fields[0]),
                  let signing = StrictBase64.decode(fields[2]), signing.count == PublicIdentity.signingLength,
                  let dsa = StrictBase64.decode(fields[3]), dsa.count == PublicIdentity.dsaLength
            else { return nil }
            entries.append(Entry(memberID: fields[0], nickname: fields[1], signing: signing, dsa: dsa))
        }
        groupID = parts[0]
        self.epoch = epoch
        name = parts[4]
        self.entries = entries
        signature = classical
        postQuantumSignature = postQuantum
    }
}

struct GroupWelcome: Equatable {
    let groupID: String
    let name: String
    let memberIDs: [String]

    var encoded: String { GroupWire.welcome + groupID + ":" + name + "\n" + memberIDs.joined(separator: "\n") }

    init(groupID: String, name: String, memberIDs: [String]) {
        self.groupID = groupID
        self.name = name
        self.memberIDs = memberIDs
    }

    init?(_ body: String) {
        guard KotlinText.hasPrefix(body, GroupWire.welcome),
              let (id, rest) = KotlinText.cut(KotlinText.dropping(GroupWire.welcome, from: body), at: 0x3a)
        else { return nil }
        let (title, lines) = KotlinText.cut(rest, at: 0x0a) ?? (rest, "")
        groupID = id
        name = title
        memberIDs = KotlinText.split(lines, at: 0x0a).filter { !KotlinText.trimmed($0).isEmpty }
    }
}

struct JoinRequest: Equatable {
    let id: String
    let token: String

    func encoded(_ prefix: String) -> String { prefix + id + ":" + token }

    init(id: String, token: String) {
        self.id = id
        self.token = token
    }

    init?(_ body: String, prefix: String) {
        guard KotlinText.hasPrefix(body, prefix),
              let (id, token) = KotlinText.cut(KotlinText.dropping(prefix, from: body), at: 0x3a)
        else { return nil }
        self.id = id
        self.token = token
    }
}

struct RoomInvitation: Codable, Equatable {
    let id: String
    let name: String
    let token: String
    let creatorID: String

    private static let groupPrefix = "STADE-GRP:"
    private static let stadiumMarker = "::STD::"

    var groupCode: String { Self.groupPrefix + packed(with: "\0") }
    func stadiumCode(after invitation: String) -> String { invitation + Self.stadiumMarker + packed(with: "\u{1f}") }

    var groupRequest: String { JoinRequest(id: id, token: token).encoded(GroupWire.join) }
    var stadiumRequest: String { StadiumBody.join(JoinRequest(id: id, token: token)).encoded }

    private func packed(with separator: String) -> String {
        Base32.encode(Data([id, name, token, creatorID].joined(separator: separator).utf8))
    }

    static func group(_ code: String) -> RoomInvitation? {
        let code = KotlinText.trimmed(code).uppercased()
        guard KotlinText.hasPrefix(code, groupPrefix) else { return nil }
        return unpacked(KotlinText.dropping(groupPrefix, from: code), separator: 0x00)
    }

    static func stadium(_ code: String) -> (invitation: String, room: RoomInvitation)? {
        guard let marker = KotlinText.trimmed(code).range(of: stadiumMarker, options: .literal) else { return nil }
        let code = KotlinText.trimmed(code)
        guard let room = unpacked(String(code[marker.upperBound...]), separator: 0x1f) else { return nil }
        return (String(code[..<marker.lowerBound]), room)
    }

    private static func unpacked(_ encoded: String, separator: UInt8) -> RoomInvitation? {
        guard let bytes = Base32.decodeStrictly(encoded) else { return nil }
        let parts = KotlinText.split(bytes.lossyText, at: separator)
        guard parts.count >= 4 else { return nil }
        return RoomInvitation(id: parts[0], name: parts[1], token: parts[2], creatorID: parts[3])
    }
}

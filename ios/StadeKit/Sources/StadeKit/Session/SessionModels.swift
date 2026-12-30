import Foundation

public struct IdentitySummary: Equatable, Sendable {
    public let stadeID: String
    public let nickname: String
    public let fingerprint: String
    public var signingKey = Data()
}

public struct SessionSettings: Codable, Equatable, Sendable {
    public static let autoLockOptions = [0, 30, 60, 300, 900, 3600, -1]

    public var autoLockSeconds = 0
    public var allowsLocalConnections = false
    public internal(set) var invitationsOpenUntil: Int64 = 0
    public var platform = PlatformSettings()

    public init() {}

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        autoLockSeconds = try values.decodeIfPresent(Int.self, forKey: .autoLockSeconds) ?? 0
        allowsLocalConnections = try values.decodeIfPresent(Bool.self, forKey: .allowsLocalConnections) ?? false
        invitationsOpenUntil = try values.decodeIfPresent(Int64.self, forKey: .invitationsOpenUntil) ?? 0
        platform = try values.decodeIfPresent(PlatformSettings.self, forKey: .platform) ?? PlatformSettings()
    }
}

public struct ChatMessage: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable {
        case waitingForSession
        case sealed
        case delivered
        case received
    }

    public let id: String
    public let contactID: String
    public let body: String
    public internal(set) var timestamp: Int64
    public internal(set) var state: State
    var vanishing: VanishMark?
    public internal(set) var ownReaction: String?
    public internal(set) var peerReaction: String?

    public var vanishes: Bool { vanishing != nil }
    var isOutgoingControl: Bool { isOutgoing && content.kind == .control }
    public var isOutgoing: Bool { state != .received }
    public var content: MessageBody { MessageBody(body) }
}

public struct Conversation: Equatable, Sendable {
    public var messages = [ChatMessage]()
    public var vanishing: VanishSession?

    public init() {}
}

public struct ChatSummary: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let nickname: String
    public let isVerified: Bool
    public let hasSession: Bool
    public let isConnected: Bool
    public let unread: Int
    public let preview: MessagePreview?
    public let lastActivity: Int64
    public let signingKey: Data
    public var isMuted = false
}

public struct MessagePreview: Equatable, Hashable, Sendable {
    public let kind: MessageKind
    public let text: String
    public let isOutgoing: Bool
}

public struct ContactDetail: Equatable, Sendable {
    public let id: String
    public let nickname: String
    public let isVerified: Bool
    public let hasSession: Bool
    public let isConnected: Bool
    public let addressCount: Int
    public let localAddress: LocalAddress?
    public let safetyNumber: String
    public let signingKey: Data
    public var isMuted = false
}

public struct SessionSnapshot: Equatable, Sendable {
    public var identity: IdentitySummary?
    public var settings = SessionSettings()
    public var chats = [ChatSummary]()
    public var groups = [GroupSummary]()
    public var stadiums = [StadiumSummary]()
    public var pendingJoins = [PendingJoin]()
    public var hasDuressPin = false
    public var versionMismatch: VersionMismatch?

    public init() {}

    public var unread: Int { chats.reduce(0) { $0 + $1.unread } + groups.reduce(0) { $0 + $1.unread } }
}

public enum VaultPresence: Equatable, Sendable {
    case absent
    case present
    case unreadable
}

public enum AcceptFailure: Error, Equatable, Sendable {
    case invalid(InvitationFailure)
    case ownInvitation
}

public struct Acceptance: Equatable, Sendable {
    public let contactID: String
    public let isNew: Bool
}

public enum MessageFailure: Error, Equatable, Sendable {
    case empty
    case invalidDuration
    case tooLong
    case unknownContact
    case unknownMessage
}

struct IdentityRecord: Codable {
    let nickname: String
    let createdAt: Int64
    let publicIdentity: PublicIdentity
    let signingPrivate: Data
    let handshakePrivate: Data
    let kemPrivate: Data
    let dsaPrivate: Data
}

struct ContactRecord: Codable, Equatable {
    let id: String
    var nickname: String
    var identity: PublicIdentity
    var addresses: [String]
    let createdAt: Int64
    var isVerified = false
    var hasSession = false
    var unconfirmedLink: UUID?
    var unread = 0
    var kind = ContactKind.direct
    var groupProtocol = 1
    var isMuted = false
    var isReAdding = false
    var isUnproven = false

    var hasConfirmedSession: Bool { hasSession && unconfirmedLink == nil }
}

extension ContactRecord {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        nickname = try values.decode(String.self, forKey: .nickname)
        identity = try values.decode(PublicIdentity.self, forKey: .identity)
        addresses = try values.decode([String].self, forKey: .addresses)
        createdAt = try values.decode(Int64.self, forKey: .createdAt)
        isVerified = try values.decode(Bool.self, forKey: .isVerified)
        hasSession = try values.decode(Bool.self, forKey: .hasSession)
        unconfirmedLink = try values.decodeIfPresent(UUID.self, forKey: .unconfirmedLink)
        unread = try values.decode(Int.self, forKey: .unread)
        kind = try values.decodeIfPresent(ContactKind.self, forKey: .kind) ?? .direct
        groupProtocol = try values.decodeIfPresent(Int.self, forKey: .groupProtocol) ?? 1
        isMuted = try values.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        isReAdding = try values.decodeIfPresent(Bool.self, forKey: .isReAdding) ?? false
        isUnproven = try values.decodeIfPresent(Bool.self, forKey: .isUnproven) ?? false
    }
}

struct SessionRecord: Codable {
    var ratchet: Data
}

struct OutgoingRecord: Codable {
    let messageID: String
    let timestamp: Int64
    let frame: Data

    var envelope: MessageEnvelope { MessageEnvelope(messageID: messageID, timestamp: timestamp, ratchetFrame: frame) }
}

struct ProcessedRecord: Codable {
    let id: String
    let time: Int64
}

import Foundation

public enum ContactKind: Int, Codable, Sendable {
    case direct = 0
    case stadium = 1
    case hidden = 2
}

public enum RoomFailure: Error, Equatable, Sendable {
    case emptyName
    case notAnInvitation
    case invalidInvitation(InvitationFailure)
    case ownInvitation
    case alreadyJoined(String)
    case noAddress
    case unknownRoom
    case unknownMember
    case unknownMessage
    case notCreator
    case noMembers
    case ownerCannotLeave
    case officialStadiumUnavailable
}

public enum MediaFailure: Error, Equatable, Sendable {
    case empty
    case voiceTooShort
}

public enum SessionEvent: Equatable, Sendable {
    case groupInvited(id: String, name: String)
    case groupJoined(id: String, name: String)
    case groupMessage(id: String)
    case groupMemberRemoved(id: String)
    case removedFromGroup(id: String, name: String)
    case stadiumInvited(id: String, name: String)
    case stadiumJoined(id: String, name: String)
    case stadiumMessage(id: String)
    case stadiumDeleted(id: String, name: String)
    case typing(contactID: String, isTyping: Bool)
}

public struct OutgoingContent: Equatable, Sendable {
    public static let minimumVoiceMilliseconds = 1000

    let body: String

    public static func image(_ image: MessageImage, caption: String = "") -> OutgoingContent {
        OutgoingContent(body: image.body(caption: KotlinText.trimmed(caption)))
    }

    public static func voice(opus: Data, milliseconds: Int) throws -> OutgoingContent {
        guard !opus.isEmpty, let duration = Int32(exactly: milliseconds) else { throw MediaFailure.empty }
        guard milliseconds >= minimumVoiceMilliseconds else { throw MediaFailure.voiceTooShort }
        return OutgoingContent(body: "STADE_VOI_V1:" + (duration.bigEndianData + opus).base64EncodedString())
    }

    public static func video(_ contents: Data, caption: String = "") throws -> OutgoingContent {
        guard !contents.isEmpty else { throw MediaFailure.empty }
        let caption = KotlinText.trimmed(caption)
        return OutgoingContent(body: "STADE_VID_V1:" + contents.base64EncodedString() + (caption.isEmpty ? "" : "\n" + caption))
    }

    public static func sticker(_ contents: Data) throws -> OutgoingContent {
        guard !contents.isEmpty else { throw MediaFailure.empty }
        return OutgoingContent(body: "STADE_STK_V1:" + contents.base64EncodedString())
    }
}

public struct ContactProfile: Codable, Equatable, Hashable, Sendable {
    public static let bioLimit = 200
    public static let statusLimit = 16

    public internal(set) var avatar: Data?
    public internal(set) var bio = ""
    public internal(set) var status = ""

    public init() {}
}

public struct Reaction: Codable, Equatable, Sendable {
    public let memberID: String
    public let emoji: String
}

public struct GroupSummary: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let isCreator: Bool
    public let isMuted: Bool
    public let memberCount: Int
    public let unread: Int
    public let preview: MessagePreview?
    public let previewSender: String?
    public let lastActivity: Int64
}

public struct GroupMember: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let isSelf: Bool
    public let isCreator: Bool
    public let isContact: Bool
    public let isConnected: Bool
}

public struct GroupDetail: Equatable, Sendable {
    public let id: String
    public let name: String
    public let creatorID: String
    public let isCreator: Bool
    public let isMuted: Bool
    public let createdAt: Int64
    public let epoch: Int64
    public let members: [GroupMember]
}

public struct GroupMessage: Equatable, Identifiable, Sendable {
    public let id: String
    public let groupID: String
    public let senderID: String
    public let senderName: String
    public let isOutgoing: Bool
    public let timestamp: Int64
    public let content: MessageBody
    public let reactions: [Reaction]
    public let deliveredCount: Int
    public let recipientCount: Int
}

public enum JoinOutcome: Equatable, Sendable {
    case requested(id: String, name: String)
    case needsContact(creatorID: String, id: String, name: String)
}

public struct PendingJoin: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let creatorID: String
    public let isStadium: Bool
}

public struct StadiumSummary: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let creatorID: String
    public let isOwner: Bool
    public let isMuted: Bool
    public let isOfficial: Bool
    public let subscriberCount: Int64
    public let about: String
    public let preview: MessagePreview?
    public let lastActivity: Int64
}

public struct StadiumMessage: Equatable, Identifiable, Sendable {
    public let id: String
    public let stadiumID: String
    public let isOutgoing: Bool
    public let timestamp: Int64
    public let content: MessageBody
}

public enum SearchCategory: Sendable {
    case photos
    case videos
    case voices
    case stickers
}

public enum RoomKind: Equatable, Hashable, Sendable {
    case contact
    case group
    case stadium
}

public struct SearchHit: Equatable, Identifiable, Sendable {
    public let id: String
    public let roomID: String
    public let kind: RoomKind
    public let roomName: String
    public let preview: MessagePreview
    public let timestamp: Int64
}

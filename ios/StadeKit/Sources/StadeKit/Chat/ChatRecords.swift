import Foundation

struct ChatRecord: Codable, Equatable {
    let key: String
    var draft: String?
    var pinnedAt: Int64?
    var archivedAt: Int64?
    var pinnedMessages: [String: Int64]?
    var status: String?
    var bio: String?
    var lastSeen: Int64?

    var isEmpty: Bool { self == ChatRecord(key: key) }
}

struct BlobRecord: Codable, Equatable {
    let key: String
    let contents: Data
}

struct OwnProfileRecord: Codable, Equatable {
    var status: String?
    var bio: String?
    var hidesTyping: Bool?
    var showsLinkPreviews: Bool?
    var unarchivesOnMessage: Bool?
    var hasSharedAvatar: Bool?
    var hasSharedProfile: Bool?
}

public struct ScheduledMessage: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let contactID: String
    public let text: String
    public let replyTo: String?
    public let scheduledAt: Int64
    public let createdAt: Int64
}

public enum StarScope: String, Codable, Sendable {
    case direct = "d"
    case group = "g"
    case stadium = "s"
}

public struct StarredReference: Codable, Equatable, Identifiable, Sendable {
    public let messageID: String
    public let scope: StarScope
    public let chatID: String
    public let starredAt: Int64

    public var id: String { messageID }
}

public struct FoundMessage: Equatable, Identifiable, Sendable {
    public let id: String
    public let body: String
    public let timestamp: Int64

    public var content: MessageBody { MessageBody(body) }
}

public struct StarredMessage: Equatable, Identifiable, Sendable {
    public let reference: StarredReference
    public let nickname: String
    public let message: FoundMessage

    public var id: String { message.id }
}

public struct ChatAttributes: Equatable, Sendable {
    public internal(set) var draft = ""
    public internal(set) var pinnedAt: Int64?
    public internal(set) var isArchived = false
    public internal(set) var isTyping = false
    public internal(set) var status = ""
    public internal(set) var bio = ""
    public internal(set) var everConnected = false
    public internal(set) var avatar: Data?

    public init() {}
}

public struct ChatPreferences: Equatable, Sendable {
    public var status = ""
    public var bio = ""
    public var avatar: Data?
    public var sendsTyping = true
    public var showsLinkPreviews = false
    public var unarchivesOnMessage = false

    public init() {}
}

public protocol ListedChat {
    var id: String { get }
    var unread: Int { get }
    var lastActivity: Int64 { get }
}

extension ChatSummary: ListedChat {}

public enum ChatOrder {
    public static func sorted<Chat: ListedChat>(_ chats: [Chat], by attributes: [String: ChatAttributes]) -> [Chat] {
        chats.sorted { left, right in
            let first = attributes[left.id]?.pinnedAt ?? 0, second = attributes[right.id]?.pinnedAt ?? 0
            return first == second ? left.lastActivity > right.lastActivity : first > second
        }
    }

    public static func matches(_ name: String, _ query: String) -> Bool { KotlinText.contains(name, query) }

    public static func archivedUnread<Chat: ListedChat>(_ chats: [Chat], by attributes: [String: ChatAttributes]) -> Int {
        chats.count { $0.unread > 0 && attributes[$0.id]?.isArchived == true }
    }
}

public enum SearchFilter: CaseIterable, Sendable {
    case all
    case media
    case voice
    case stickers

    func includes(_ kind: MessageKind) -> Bool {
        switch self {
        case .all: kind == .text
        case .media: kind == .image || kind == .video
        case .voice: kind == .voice
        case .stickers: kind == .sticker
        }
    }
}

public struct MessageMatch: Equatable, Identifiable, Sendable {
    public let scope: StarScope
    public let chatID: String
    public let nickname: String
    public let message: FoundMessage

    public var id: String { chatID + "|" + message.id }
}

public struct StickerPack: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let author: String
    public let createdAt: Int64
}

public struct Sticker: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let contents: Data
    public let createdAt: Int64
    public let packID: String?
    let hash: String?
}

public struct StickerImportResult: Equatable, Sendable {
    public internal(set) var packs = [String]()
    public internal(set) var added = 0
    public internal(set) var duplicates = 0
    public internal(set) var unreadable = 0
}

struct TypingState {
    static let expiry = Duration.seconds(10)
    private var deadlines = [String: ContinuousClock.Instant]()

    mutating func set(_ contactID: String, _ isTyping: Bool) {
        deadlines[contactID] = isTyping ? .now + Self.expiry : nil
    }

    mutating func clear() { deadlines = [:] }
    func contains(_ contactID: String) -> Bool { deadlines[contactID].map { $0 > .now } ?? false }
}

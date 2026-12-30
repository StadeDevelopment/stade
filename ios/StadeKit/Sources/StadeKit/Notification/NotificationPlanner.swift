import Foundation

public struct NotificationChat: Equatable, Sendable {
    public let key: String
    public let title: String
    public let unread: Int
    public let preview: MessagePreview?
    public var isMuted = false
    public var isArchived = false
    public var avatar: Data?
    public var paletteIndex: Int?

    public init(key: String, title: String, unread: Int, preview: MessagePreview?) {
        self.key = key
        self.title = title
        self.unread = unread
        self.preview = preview
    }
}

public protocol ChatMuteReading {
    func isMuted(_ chatKey: String) -> Bool
}

public struct LocalNotification: Equatable, Sendable {
    public static let hiddenID = "messages"

    public let id: String
    public let title: String
    public let body: String
    public var chat: NotificationChat?

    public static func id(of key: String) -> String { "chat." + key }
}

public enum NotificationAction: Equatable, Sendable {
    case show(LocalNotification)
    case remove([String])
}

public struct NotificationPlanner: Sendable {
    private var known: [String: Int]?

    public init() {}

    public mutating func reset() { known = nil }

    public mutating func plan(
        _ chats: [NotificationChat], settings: PlatformSettings, openChat: String?, strings: AppStrings
    ) -> [NotificationAction] {
        let unread = Dictionary(chats.map { ($0.key, $0.unread) }) { first, _ in first }
        guard let previous = known else {
            known = unread
            return []
        }
        known = unread
        let total = chats.filter { !$0.isArchived }.reduce(0) { $0 + $1.unread }
        var actions = [NotificationAction]()
        var finished = previous.keys.filter { previous[$0] != 0 && unread[$0, default: 0] == 0 }.sorted().map(LocalNotification.id)
        if total == 0, previous.values.contains(where: { $0 > 0 }) { finished.append(LocalNotification.hiddenID) }
        if !finished.isEmpty { actions.append(.remove(finished)) }
        guard settings.notificationsEnabled else { return actions }
        let arrivals = chats.filter {
            $0.unread > previous[$0.key, default: 0] && !$0.isMuted && !$0.isArchived && $0.key != openChat
        }
        if settings.notificationsHideContent {
            if !arrivals.isEmpty {
                actions.append(.show(LocalNotification(
                    id: LocalNotification.hiddenID, title: "Stade", body: strings(.notifNewMessages, total)
                )))
            }
        } else {
            actions += arrivals.map {
                .show(LocalNotification(
                    id: LocalNotification.id(of: $0.key), title: $0.title, body: strings.notificationBody($0.preview), chat: $0
                ))
            }
        }
        return actions
    }

    public static func stadiumMessage(
        _ chat: NotificationChat, unread: Int, settings: PlatformSettings, strings: AppStrings
    ) -> LocalNotification? {
        guard settings.notificationsEnabled else { return nil }
        guard settings.notificationsHideContent else {
            return LocalNotification(
                id: LocalNotification.id(of: chat.key), title: chat.title, body: strings.notificationBody(chat.preview), chat: chat
            )
        }
        guard unread > 0 else { return nil }
        return LocalNotification(id: LocalNotification.hiddenID, title: "Stade", body: strings(.notifNewMessages, unread))
    }

    public static func removedFromGroup(
        _ name: String, key: String, isArchived: Bool, settings: PlatformSettings, strings: AppStrings
    ) -> LocalNotification? {
        guard settings.notificationsEnabled, !settings.notificationsHideContent, !isArchived else { return nil }
        return LocalNotification(
            id: LocalNotification.id(of: key), title: name, body: strings(.removedFromGroupNotification, name)
        )
    }
}

extension AppStrings {
    private static let previewLimit = 120

    public func notificationBody(_ preview: MessagePreview?) -> String {
        guard let preview, !preview.isOutgoing, preview.kind != .control else { return self(.notifNewMessageFallback) }
        return text(of: preview)
    }

    func text(of preview: MessagePreview) -> String {
        switch preview.kind {
        case .image: return self(.photoMessage)
        case .voice: return self(.voiceMessage)
        case .video: return self(.videoMessage)
        case .sticker: return self(.stickerMessage)
        case .unsupported, .control: return self(.unsupportedMessage)
        case .text:
            var units = Array(preview.text.utf16.prefix { $0 != 0x0a }.prefix(Self.previewLimit))
            if let last = units.last, UTF16.isLeadSurrogate(last) { units.removeLast() }
            return String(decoding: units, as: UTF16.self)
        }
    }
}

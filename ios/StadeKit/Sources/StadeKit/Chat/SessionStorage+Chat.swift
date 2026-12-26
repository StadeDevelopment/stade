import Foundation

extension SessionStorage {
    static let ownKey = "own"
    static let maximumWallpaper = 2 * 1024 * 1024
    private static let chatKinds: [RecordKind] = [
        .profile, .avatar, .chat, .wallpaper, .scheduled, .star, .stickerPack, .sticker, .linkPreview
    ]

    func directContacts() throws -> [ContactRecord] { try contacts().filter(\.isDirect) }

    func chat(_ key: String) throws -> ChatRecord { try value(.chat, id: key) ?? ChatRecord(key: key) }

    func chats() throws -> [ChatRecord] { try values(.chat) }

    func change(chat key: String, _ body: (inout ChatRecord) -> Void) throws {
        let known = try chat(key)
        var changed = known
        body(&changed)
        guard changed != known else { return }
        if changed.isEmpty { try records.delete(.chat, id: key) } else { try put(.chat, id: key, changed) }
    }

    var ownSettings: OwnProfileRecord {
        get throws { try value(.profile, id: Self.ownKey) ?? OwnProfileRecord() }
    }

    func save(_ profile: OwnProfileRecord) throws { try put(.profile, id: Self.ownKey, profile) }

    func blob(_ kind: RecordKind, _ key: String) throws -> Data? {
        let record: BlobRecord? = try value(kind, id: key)
        return record?.contents
    }

    func blobs(_ kind: RecordKind) throws -> [String: Data] {
        let records: [BlobRecord] = try values(kind)
        return Dictionary(records.map { ($0.key, $0.contents) }) { $1 }
    }

    func save(_ contents: Data?, as kind: RecordKind, _ key: String) throws {
        if let contents, !contents.isEmpty {
            try put(kind, id: key, BlobRecord(key: key, contents: contents))
        } else {
            try records.delete(kind, id: key)
        }
    }

    func scheduled(for contactID: String? = nil) throws -> [ScheduledMessage] {
        let messages: [ScheduledMessage] = try values(.scheduled)
        return messages.filter { contactID == nil || $0.contactID == contactID }.sorted { $0.scheduledAt < $1.scheduledAt }
    }

    func save(_ message: ScheduledMessage) throws { try put(.scheduled, id: message.id, message) }
    func removeScheduled(_ id: String) throws { try records.delete(.scheduled, id: id) }

    func stars() throws -> [StarredReference] {
        let stars: [StarredReference] = try values(.star)
        return stars.sorted { $0.starredAt > $1.starredAt }
    }

    func save(_ star: StarredReference) throws { try put(.star, id: star.messageID, star) }
    func removeStar(_ messageID: String) throws { try records.delete(.star, id: messageID) }

    func stickers() throws -> [Sticker] {
        let stickers: [Sticker] = try values(.sticker)
        return stickers.enumerated().sorted { ($0.element.createdAt, $0.offset) > ($1.element.createdAt, $1.offset) }.map(\.element)
    }

    func stickerPacks() throws -> [StickerPack] {
        let packs: [StickerPack] = try values(.stickerPack)
        return packs.enumerated().sorted { ($0.element.createdAt, $0.offset) > ($1.element.createdAt, $1.offset) }.map(\.element)
    }

    func save(_ sticker: Sticker) throws { try put(.sticker, id: sticker.id, sticker) }
    func save(_ pack: StickerPack) throws { try put(.stickerPack, id: pack.id, pack) }

    func linkPreview(for url: String) throws -> LinkPreview? { try value(.linkPreview, id: url) }
    func save(_ preview: LinkPreview) throws { try put(.linkPreview, id: preview.url, preview) }

    func removeMarks(of messageID: String, in contactID: String) throws {
        if try records.contains(.star, id: messageID) { try removeStar(messageID) }
        guard try chat(contactID).pinnedMessages?[messageID] != nil else { return }
        try change(chat: contactID) { $0.unpin(messageID) }
    }

    func removeChatData(of contactID: String) throws {
        for star in try stars() where star.scope == .direct && star.chatID == contactID { try removeStar(star.messageID) }
        for message in try scheduled(for: contactID) { try removeScheduled(message.id) }
        for kind in [RecordKind.chat, .avatar, .wallpaper] { try records.delete(kind, id: contactID) }
    }

    func exportChatData(_ append: (RecordKind, Data) throws -> Void) throws {
        for kind in Self.chatKinds {
            for contents in try records.list(kind) { try append(kind, contents) }
        }
    }

    func restoreChatData(_ item: BackupItem) throws {
        func decoded<Value: Decodable>(_ type: Value.Type) throws -> Value {
            guard let value = try? JSONDecoder().decode(type, from: item.contents) else { throw BackupFailure.damaged }
            return value
        }
        switch item.kind {
        case .profile: try save(decoded(OwnProfileRecord.self))
        case .avatar, .wallpaper:
            let record = try decoded(BlobRecord.self)
            guard record.contents.count <= Self.maximumWallpaper else { throw BackupFailure.damaged }
            try save(record.contents, as: item.kind, record.key)
        case .chat:
            let record = try decoded(ChatRecord.self)
            try put(.chat, id: record.key, record)
        case .scheduled: try save(decoded(ScheduledMessage.self))
        case .star: try save(decoded(StarredReference.self))
        case .stickerPack: try save(decoded(StickerPack.self))
        case .sticker:
            let sticker = try decoded(Sticker.self)
            guard sticker.contents.count <= Attachment.maximumBytes else { throw BackupFailure.damaged }
            try save(sticker)
        case .linkPreview: try save(decoded(LinkPreview.self))
        default: throw BackupFailure.damaged
        }
    }
}

extension ContactRecord {
    var isDirect: Bool { true }
}

extension ChatRecord {
    mutating func unpin(_ messageID: String) {
        pinnedMessages?[messageID] = nil
        if pinnedMessages?.isEmpty == true { pinnedMessages = nil }
    }
}

import Foundation

extension StadeSession {
    private static let maximumDraft = 20_000
    private static let searchLimit = 500
    private static let globalSearchLimit = 50
    public static let scheduleInterval = Duration.seconds(15)

    public func chatAttributes() throws -> [String: ChatAttributes] {
        let storage = try stored()
        var attributes = [String: ChatAttributes]()
        for record in try storage.chats() {
            var entry = ChatAttributes()
            entry.draft = record.draft ?? ""
            entry.pinnedAt = record.pinnedAt
            entry.isArchived = record.archivedAt != nil
            entry.status = record.status ?? ""
            entry.bio = record.bio ?? ""
            entry.everConnected = record.lastSeen != nil
            attributes[record.key] = entry
        }
        for (key, contents) in try storage.blobs(.avatar) where key != SessionStorage.ownKey {
            attributes[key, default: ChatAttributes()].avatar = contents
        }
        for contact in try storage.directContacts() where typing.contains(contact.id) {
            attributes[contact.id, default: ChatAttributes()].isTyping = true
        }
        return attributes
    }

    public func draft(in chat: String) throws -> String { try stored().chat(chat).draft ?? "" }

    public func saveDraft(_ text: String, in chat: String) throws {
        let kept = KotlinText.trimmed(text).isEmpty ? nil : KotlinText.taking(Self.maximumDraft, of: text.utf16)
        try stored().change(chat: chat) { $0.draft = kept }
    }

    public func setPinned(_ isPinned: Bool, chat: String) throws { try edit(chat) { $0.pinnedAt = isPinned ? now() : nil } }
    public func setArchived(_ isArchived: Bool, chat: String) throws { try edit(chat) { $0.archivedAt = isArchived ? now() : nil } }

    public func isQuietlyArchived(_ chat: String) throws -> Bool {
        let storage = try stored()
        return try storage.chat(chat).archivedAt != nil && storage.ownSettings.unarchivesOnMessage != true
    }

    public func setPinned(_ isPinned: Bool, message messageID: String, in chat: String) throws {
        let time = now()
        try edit(chat) {
            if isPinned { $0.pinnedMessages = ($0.pinnedMessages ?? [:]).merging([messageID: time]) { $1 } } else { $0.unpin(messageID) }
        }
    }

    public func pinnedMessages(in chat: String) throws -> [String] {
        try (stored().chat(chat).pinnedMessages ?? [:]).sorted { ($0.value, $0.key) > ($1.value, $1.key) }.map(\.key)
    }

    public func setStarred(_ isStarred: Bool, message messageID: String, scope: StarScope = .direct, in chat: String) throws {
        let storage = try stored()
        if isStarred {
            try storage.save(StarredReference(messageID: messageID, scope: scope, chatID: chat, starredAt: now()))
        } else {
            try storage.removeStar(messageID)
        }
        changeFeed.yield()
    }

    public func starredReferences() throws -> [StarredReference] { try stored().stars() }

    public func starredMessages() throws -> [StarredMessage] {
        let storage = try stored()
        try storage.endExpiredVanishSessions(now: now())
        return try storage.stars().compactMap { star in
            guard let (name, message) = try storage.starred(star) else { return nil }
            return StarredMessage(reference: star, nickname: name, message: message)
        }
    }

    public func unstarAll() throws {
        let storage = try stored()
        try storage.records.transaction { for star in try storage.stars() { try storage.removeStar(star.messageID) } }
        changeFeed.yield()
    }

    public func deleteMessages(_ ids: Set<String>, in contactID: String) throws {
        let storage = try stored()
        guard var contact = try storage.contact(contactID) else { throw MessageFailure.unknownContact }
        try storage.records.transaction {
            for id in ids { try storage.removeMessage(id, with: contactID) }
            let received = try storage.receivedCount(of: ChatMessage.self, in: contactID)
            if contact.unread > received {
                contact.unread = received
                try storage.save(contact)
            }
        }
        changeFeed.yield()
    }

    public func search(
        _ query: String, filter: SearchFilter = .all, scope: StarScope = .direct, in chat: String
    ) async throws -> [String] {
        let wanted = KotlinText.trimmed(query)
        guard filter != .all || !wanted.isEmpty else { return [] }
        try stored().endExpiredVanishSessions(now: now())
        return try await matches(scope, in: chat, for: wanted, filter).prefix(Self.searchLimit).map(\.id)
    }

    public func searchEverywhere(_ query: String) async throws -> [MessageMatch] {
        let wanted = KotlinText.trimmed(query)
        guard !wanted.isEmpty else { return [] }
        let storage = try stored()
        try storage.endExpiredVanishSessions(now: now())
        var chats: [(scope: StarScope, id: String, name: String)] = try storage.directContacts().map { (.direct, $0.id, $0.nickname) }
        chats += try storage.groups().map { (.group, $0.id, $0.name) }
        chats += try storage.stadiums().map { (.stadium, $0.id, $0.name) }
        var found = [MessageMatch]()
        for chat in chats {
            found += try await matches(chat.scope, in: chat.id, for: wanted, .all).map {
                let message = FoundMessage(id: $0.id, body: $0.body, timestamp: $0.timestamp)
                return MessageMatch(scope: chat.scope, chatID: chat.id, nickname: chat.name, message: message)
            }
            found = Array(found.sorted { $0.message.timestamp > $1.message.timestamp }.prefix(Self.globalSearchLimit))
        }
        return found
    }

    private func matches(
        _ scope: StarScope, in chat: String, for query: String, _ filter: SearchFilter
    ) async throws -> [MessageBrief] {
        switch scope {
        case .direct: try await scan(ChatMessage.self, in: chat, for: query, filter)
        case .group: try await scan(GroupMessageRecord.self, in: chat, for: query, filter).sorted { $0.timestamp > $1.timestamp }
        case .stadium: try await scan(StadiumMessageRecord.self, in: chat, for: query, filter).sorted { $0.timestamp > $1.timestamp }
        }
    }

    public func schedule(_ text: String, to contactID: String, at time: Int64, replyingTo target: String? = nil, clearingDraft: Bool = false) throws {
        let body = KotlinText.trimmed(text)
        guard !body.isEmpty else { throw MessageFailure.empty }
        guard MessageBody.isPlainText(body) else { throw MessageFailure.reserved }
        let sent = target.map { MessageBody.reply(to: $0, body) } ?? body
        guard sent.utf8.count <= Self.waitingLimit else { throw MessageFailure.tooLong }
        let storage = try stored()
        _ = try knownContact(contactID, in: storage)
        let message = ScheduledMessage(id: try newID(), contactID: contactID, text: body, replyTo: target, scheduledAt: time, createdAt: now())
        try storage.records.transaction {
            try storage.save(message)
            if clearingDraft { try storage.change(chat: contactID) { $0.draft = nil } }
        }
        changeFeed.yield()
    }

    public func scheduledMessages(for contactID: String) throws -> [ScheduledMessage] { try stored().scheduled(for: contactID) }

    public func cancelScheduled(_ id: String) throws {
        try stored().removeScheduled(id)
        changeFeed.yield()
    }

    public func sendDueMessages() async throws {
        let time = now()
        for message in try stored().scheduled() where message.scheduledAt <= time {
            let storage = try stored()
            guard (try? sendDue(message, from: storage)) == true else { continue }
            offerSoon(to: message.contactID)
        }
    }

    private func sendDue(_ message: ScheduledMessage, from storage: SessionStorage) throws -> Bool {
        guard try storage.scheduled(for: message.contactID).contains(where: { $0.id == message.id }) else { return false }
        let contact = try storage.contact(message.contactID)
        let target = try message.replyTo.flatMap { try storage.message($0, with: message.contactID)?.id }
        try storage.records.transaction {
            if let contact, contact.isDirect { try enqueue(message.text, id: message.id, for: contact, replyingTo: target, in: storage) }
            try storage.removeScheduled(message.id)
        }
        return true
    }

    public func wallpaper(in chat: String) throws -> Data? { try stored().blob(.wallpaper, chat) }

    public func wallpaperStamp() throws -> Data {
        try stored().records.versions(.wallpaper, parent: "").reduce(into: Data()) { $0 += $1.nonce }
    }

    public func setWallpaper(_ contents: Data?, in chat: String) throws {
        let prepared = try contents.map { try MessageImage(preparing: $0).data }
        guard prepared?.count ?? 0 <= SessionStorage.maximumWallpaper else { throw MessageImage.Failure.tooLarge }
        try stored().save(prepared, as: .wallpaper, chat)
        changeFeed.yield()
    }

    public func linkPreview(for url: String, using loader: any LinkPreviewLoader) async throws -> LinkPreview? {
        guard try stored().ownSettings.showsLinkPreviews == true else { return nil }
        if let known = try stored().linkPreview(for: url) { return known }
        guard let address = URL(string: url), ["http", "https"].contains(address.scheme?.lowercased()) else { return nil }
        guard let preview = (try? await Self.load(address, named: url, using: loader)) ?? nil else { return nil }
        try stored().save(preview)
        return preview
    }

    private static func load(_ address: URL, named url: String, using loader: any LinkPreviewLoader) async throws -> LinkPreview? {
        try await withThrowingTaskGroup(of: LinkPreview?.self) { group in
            group.addTask {
                let page = try await loader.page(at: address)
                let type = page.contentType.lowercased().split(separator: ";").first.map { KotlinText.trimmed(String($0)) }
                return type == "text/html" ? LinkPreview(url: url, page: page.contents) : nil
            }
            group.addTask {
                try await Task.sleep(for: LinkPreview.timeLimit)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
    }

    private func edit(_ chat: String, _ body: (inout ChatRecord) -> Void) throws {
        try stored().change(chat: chat, body)
        changeFeed.yield()
    }
}

extension FoundMessage {
    init(_ message: ChatMessage) { self.init(id: message.id, body: message.body, timestamp: message.timestamp) }
    init(_ message: GroupMessageRecord) { self.init(id: message.id, body: message.body, timestamp: message.timestamp) }
    init(_ message: StadiumMessageRecord) { self.init(id: message.id, body: message.body, timestamp: message.timestamp) }
}

extension SessionStorage {
    fileprivate func starred(_ star: StarredReference) throws -> (String, FoundMessage)? {
        switch star.scope {
        case .direct:
            guard let contact = try contact(star.chatID), let message = try message(star.messageID, with: star.chatID) else { return nil }
            return (contact.nickname, FoundMessage(message))
        case .group:
            guard let group = try group(star.chatID), let message = try groupMessage(star.messageID), message.groupID == group.id
            else { return nil }
            return (group.name, FoundMessage(message))
        case .stadium:
            guard let stadium = try stadium(star.chatID), let message = try stadiumMessage(star.messageID, in: stadium.id)
            else { return nil }
            return (stadium.name, FoundMessage(message))
        }
    }
}

import Foundation
import StadeCrypto

struct DeferredEnvelope: Error {}

private struct Farewell: Codable {
    let messageID: String
    let forgets: Bool
}

extension StadeSession: HandshakeDirectory {
    public func storedPeer(stadeID: String, signingKey: Data) throws -> PeerRecord? {
        let known = try stored().contacts().filter(\.hasConfirmedSession)
        return (known.first { $0.id == stadeID } ?? known.first { $0.identity.signing == signingKey })
            .map { PeerRecord(identity: $0.identity, isDirect: $0.kind == .direct) }
    }

    public func intent(toward stadeID: String) throws -> PeerIntent {
        let storage = try stored()
        return PeerIntent(
            isForgotten: try storage.forgotten.contains(stadeID), isReAdding: try storage.contact(stadeID)?.isReAdding ?? false,
            joinsStadium: try storage.stadiumJoin(from: stadeID) != nil
        )
    }

    public func admission(of stadeID: String) throws -> PeerAdmission {
        let storage = try stored()
        if let known = try storage.contact(stadeID), !known.hasConfirmedSession { return .granted }
        if try storage.stadiumJoin(from: stadeID) != nil { return .granted }
        if try storage.settings.invitationsOpenUntil > now() { return .granted }
        return try admitsSubscribers() ? .subscribersOnly : .refused
    }

    public func admitsSubscribers() throws -> Bool {
        let storage = try stored()
        guard let window: AdmissionWindow = try storage.decodedNote(NoteKey.stadiumAdmission) else { return false }
        let time = now()
        if window.closesAt <= time || time < window.openedAt {
            try storage.setNote(NoteKey.stadiumAdmission, nil)
            return false
        }
        return true
    }

    func kind(of known: ContactRecord?, negotiated: Negotiated, in storage: SessionStorage) throws -> ContactKind {
        let id = negotiated.peer.stadeID
        if known?.kind == .direct { return .direct }
        if try storage.stadiumJoin(from: id) != nil || negotiated.isSubscriber { return .stadium }
        if known?.kind == .stadium, try storage.isInStadium(with: id) { return .stadium }
        return known?.kind == .hidden && !negotiated.peer.requestsReAdd && known?.isReAdding != true ? .hidden : .direct
    }

    func queue(
        _ body: String, id: String? = nil, at time: Int64? = nil, room: String? = nil, isAutomatic: Bool = false,
        for contact: ContactRecord, in storage: SessionStorage
    ) throws {
        let parcel = ParcelRecord(
            contactID: contact.id, messageID: try id ?? newID(), timestamp: time ?? now(), body: body, roomID: room,
            isAutomatic: isAutomatic
        )
        guard try !storage.hasParcel(parcel.messageID, to: contact.id) else { return }
        if var ratchet = try storage.ratchet(for: contact) {
            try seal(parcel, for: contact, with: &ratchet, in: storage)
            try storage.save(ratchet, for: contact.id)
        } else {
            guard body.utf8.count <= WireRecord.maximumPayload / 2 else { throw MessageFailure.tooLong }
            try storage.save(parcel)
        }
        recipients.insert(contact.id)
    }

    func queueAutomatically(
        _ body: String, id: String? = nil, at time: Int64? = nil, room: String?, for contact: ContactRecord, in storage: SessionStorage
    ) throws {
        do {
            try queue(body, id: id, at: time, room: room, isAutomatic: true, for: contact, in: storage)
        } catch MessageFailure.tooLong {
            return
        }
    }

    func queueOnce(_ body: String, room: String?, for contact: ContactRecord, in storage: SessionStorage) throws {
        guard try !storage.parcels(to: contact.id).contains(where: { KotlinText.sameBytes($0.body, body) }) else { return }
        try queueAutomatically(body, room: room, for: contact, in: storage)
    }

    private func seal(
        _ parcel: ParcelRecord, for contact: ContactRecord, with ratchet: inout DoubleRatchet, in storage: SessionStorage
    ) throws {
        let outgoing = try sealed(
            parcel.body, id: parcel.messageID, timestamp: parcel.timestamp, for: contact, with: &ratchet, in: storage
        )
        try storage.save(parcel)
        try storage.save(outgoing, to: contact.id)
    }

    func resealParcels(for contact: ContactRecord, with ratchet: inout DoubleRatchet, in storage: SessionStorage) throws {
        for parcel in try storage.parcels(to: contact.id) {
            do {
                try seal(parcel, for: contact, with: &ratchet, in: storage)
            } catch MessageFailure.tooLong {
                try storage.removeParcel(parcel.messageID, to: contact.id)
            }
        }
    }

    func announce(_ event: SessionEvent) { announcements.append(event) }

    func flushRecipients() {
        for event in announcements { eventFeed.yield(event) }
        announcements = []
        let waiting = recipients
        recipients = []
        guard !waiting.isEmpty else { return }
        changeFeed.yield()
        for id in waiting where links[id] != nil { Task { await self.offerOutgoing(to: id) } }
    }

    func acknowledgeParcel(_ messageID: String, to contactID: String, in storage: SessionStorage) throws -> Bool {
        try storage.removeParcel(messageID, to: contactID)
        if let message = try storage.groupMessage(messageID) {
            try recordDelivery(of: messageID, to: contactID, in: message.groupID, storage)
        }
        guard let farewell: Farewell = try storage.decodedNote(NoteKey.farewell(contactID)), farewell.messageID == messageID
        else { return false }
        try storage.setNote(NoteKey.farewell(contactID), nil)
        if farewell.forgets, try isReleasable(contactID, in: storage) { try storage.setForgotten(contactID, true) }
        return true
    }

    func bidFarewell(to contactID: String, with messageID: String, forgets: Bool, in storage: SessionStorage) throws {
        try storage.setNote(NoteKey.farewell(contactID), encoding: Farewell(messageID: messageID, forgets: forgets))
    }

    func isReleasable(_ contactID: String, in storage: SessionStorage) throws -> Bool {
        guard let contact = try storage.contact(contactID), contact.kind == .stadium else { return false }
        return try !storage.isNeeded(contactID) && storage.messages(with: contactID, newest: 1).isEmpty
    }

    func release(subscriber contactID: String) {
        Task {
            try? await Task.sleep(for: .seconds(2))
            await self.releaseNow(contactID)
        }
    }

    private func releaseNow(_ contactID: String) async {
        guard let storage = try? stored(), (try? isReleasable(contactID, in: storage)) == true,
              (try? storage.removeContact(contactID)) != nil
        else { return }
        changeFeed.yield()
        await links.removeValue(forKey: contactID)?.connection.close()
    }

    func greet(_ contactID: String, isNew: Bool) throws {
        let storage = try stored()
        guard let contact = try storage.contact(contactID) else { return }
        try storage.records.transaction {
            if isNew, contact.kind == .direct { try greetDirectContact(contact, in: storage) }
            if let join = try storage.groupJoin(from: contactID) {
                try queueOnce(JoinRequest(id: join.id, token: join.token).encoded(GroupWire.join), room: nil, for: contact, in: storage)
            }
            for group in try storage.groups(with: contactID) { try announceRoster(of: group, to: contact, in: storage) }
            try greetInStadiums(contact, in: storage)
        }
        flushRecipients()
    }

    func applyRoom(
        _ body: String, _ envelope: MessageEnvelope, from contact: ContactRecord, in storage: SessionStorage
    ) throws -> Bool {
        if KotlinText.sameBytes(body, GroupWire.promotion) {
            guard contact.kind != .direct, try storage.isNeeded(contact.id) else { return true }
            var promoted = contact
            promoted.kind = .direct
            try storage.save(promoted)
            try greetDirectContact(promoted, in: storage)
            return true
        }
        if try applyProfile(body, from: contact, in: storage) { return true }
        if try applyGroup(body, envelope, from: contact, in: storage) { return true }
        guard StadiumBody.isStadium(body) else { return false }
        if let stadium = StadiumBody(body) { try applyStadium(stadium, envelope, from: contact, in: storage) }
        return true
    }

    func roomName(_ name: String) throws -> String {
        let name = DisplayName.sanitize(name)
        guard !name.isEmpty else { throw RoomFailure.emptyName }
        return name
    }

    func roomPreview(_ body: String, isOutgoing: Bool) -> MessagePreview {
        let content = MessageBody(body)
        let text = content.kind == .text ? content.content : content.caption
        return MessagePreview(kind: content.kind, text: String(text.prefix(200)), isOutgoing: isOutgoing)
    }

    func pendingJoins(in storage: SessionStorage) throws -> [PendingJoin] {
        try storage.notes().compactMap { note in
            let isStadium = note.key.hasPrefix(NoteKey.stadiumJoin(""))
            guard isStadium || note.key.hasPrefix(NoteKey.groupJoin("")) else { return nil }
            let join = try JSONDecoder().decode(RoomInvitation.self, from: Data(note.value.utf8))
            return PendingJoin(id: join.id, name: DisplayName.sanitize(join.name), creatorID: join.creatorID, isStadium: isStadium)
        }
    }

    public func cancelJoin(_ join: PendingJoin) throws {
        let storage = try stored()
        try storage.setNote(join.isStadium ? NoteKey.stadiumJoin(join.creatorID) : NoteKey.groupJoin(join.creatorID), nil)
        if join.isStadium, let contact = try storage.contact(join.creatorID), !contact.hasSession,
           try isReleasable(join.creatorID, in: storage) {
            try storage.removeContact(join.creatorID)
        }
        changeFeed.yield()
    }

    public func setMuted(contact id: String, _ isMuted: Bool) throws { try change(id) { $0.isMuted = isMuted } }

    public func search(_ query: String, in room: RoomKind, id: String, limit: Int = 500) throws -> [String] {
        let query = KotlinText.trimmed(query)
        guard !query.isEmpty else { return [] }
        return try texts(in: room, id: id).filter { $0.isText && Self.contains($0.text, query) }.prefix(limit).map(\.id)
    }

    public func messages(of category: SearchCategory, in room: RoomKind, id: String, limit: Int = 500) throws -> [String] {
        let kind: MessageKind = switch category {
        case .photos: .image
        case .videos: .video
        case .voices: .voice
        case .stickers: .sticker
        }
        return try texts(in: room, id: id).filter { $0.kind == kind }.prefix(limit).map(\.id)
    }

    public func search(_ query: String, limit: Int = 50) throws -> [SearchHit] {
        let query = KotlinText.trimmed(query)
        guard !query.isEmpty else { return [] }
        let storage = try stored()
        try storage.endExpiredVanishSessions(now: now())
        var rooms = [(RoomKind, String, String)]()
        for contact in try storage.contacts() where contact.kind == .direct { rooms.append((.contact, contact.id, contact.nickname)) }
        for group in try storage.groups() { rooms.append((.group, group.id, group.name)) }
        for stadium in try storage.stadiums() { rooms.append((.stadium, stadium.id, stadium.name)) }
        return try rooms.flatMap { kind, id, name in
            try texts(in: kind, id: id).filter { $0.isText && Self.contains($0.text, query) }.map {
                SearchHit(id: $0.id, roomID: id, kind: kind, roomName: name, preview: $0.preview, timestamp: $0.timestamp)
            }
        }.sorted { $0.timestamp > $1.timestamp }.prefix(limit).map { $0 }
    }

    private struct SearchableMessage {
        let id: String
        let kind: MessageKind
        let text: String
        let timestamp: Int64
        let preview: MessagePreview
        var isText: Bool { kind == .text }
    }

    private static func contains(_ text: String, _ query: String) -> Bool {
        text.range(of: query, options: [.caseInsensitive]) != nil
    }

    private func texts(in room: RoomKind, id: String) throws -> [SearchableMessage] {
        let storage = try stored()
        func entry(_ messageID: String, _ body: String, _ timestamp: Int64, _ isOutgoing: Bool) -> SearchableMessage {
            let content = MessageBody(body)
            return SearchableMessage(
                id: messageID, kind: content.kind, text: content.kind == .text ? content.content : "", timestamp: timestamp,
                preview: roomPreview(body, isOutgoing: isOutgoing)
            )
        }
        let entries = switch room {
        case .contact:
            try conversation(with: id).messages.map { entry($0.id, $0.body, $0.timestamp, $0.isOutgoing) }
        case .group:
            try storage.groupMessages(in: id).map { entry($0.id, $0.body, $0.timestamp, $0.isOutgoing) }
        case .stadium:
            try storage.stadiumMessages(in: id).map { entry($0.id, $0.body, $0.timestamp, $0.isOutgoing) }
        }
        return entries.sorted { $0.timestamp > $1.timestamp }
    }
}

struct AdmissionWindow: Codable {
    static let length: Int64 = 7 * 24 * 60 * 60 * 1000

    let openedAt: Int64
    let closesAt: Int64
}

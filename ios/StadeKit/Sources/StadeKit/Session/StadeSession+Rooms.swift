import Foundation
import StadeCrypto

struct DeferredEnvelope: Error {}

private struct Farewell: Codable {
    let messageID: String
    let forgets: Bool
}

extension StadeSession: HandshakeDirectory {
    static let waitingLimit = WireRecord.maximumPayload / 4 * 3 - 16 * 1024

    public func storedPeer(stadeID: String, signingKey: Data) throws -> PeerRecord? {
        let known = try stored().contacts().filter(\.hasConfirmedSession)
        return (known.first { $0.id == stadeID } ?? known.first { $0.identity.signing == signingKey })
            .map { PeerRecord(identity: $0.identity, isDirect: $0.kind == .direct) }
    }

    public func intent(toward stadeID: String) throws -> PeerIntent {
        let storage = try stored()
        return PeerIntent(
            isForgotten: try storage.forgotten.contains(stadeID), isReAdding: try storage.contact(stadeID)?.isReAdding ?? false,
            joinsStadium: try !storage.stadiumJoins(from: stadeID).isEmpty
        )
    }

    public func admission(of stadeID: String) throws -> PeerAdmission {
        let storage = try stored()
        if let known = try storage.contact(stadeID), !known.hasConfirmedSession || known.isReAdding || known.isUnproven { return .granted }
        return try openAdmission(of: stadeID, in: storage)
    }

    private func openAdmission(of stadeID: String, in storage: SessionStorage) throws -> PeerAdmission {
        if try !storage.stadiumJoins(from: stadeID).isEmpty { return .granted }
        if try radarExchange.isOpen() || storage.settings.invitationsOpenUntil > now() { return .granted }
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
        if try !storage.stadiumJoins(from: id).isEmpty || negotiated.isSubscriber { return .stadium }
        if known?.kind == .stadium, try storage.isInStadium(with: id) { return .stadium }
        if let known, known.isUnproven, try openAdmission(of: id, in: storage) != .granted { return known.kind }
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
        try checkLength(of: body)
        if var ratchet = try storage.ratchet(for: contact) {
            try seal(parcel, for: contact, with: &ratchet, in: storage)
            try storage.save(ratchet, for: contact.id)
        } else {
            try storage.save(parcel)
        }
        recipients.insert(contact.id)
    }

    func checkLength(of body: String) throws {
        guard body.utf8.count <= Self.waitingLimit else { throw MessageFailure.tooLong }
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

    func greet(_ contactID: String) throws {
        let storage = try stored()
        guard let contact = try storage.contact(contactID) else { return }
        try storage.records.transaction {
            for join in try storage.groupJoins(from: contactID) {
                try queueOnce(join.groupRequest, room: nil, for: contact, in: storage)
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
            let isStadium = note.key.hasPrefix(NoteKey.stadiumJoins)
            guard isStadium || note.key.hasPrefix(NoteKey.groupJoins) else { return nil }
            let join = try JSONDecoder().decode(RoomInvitation.self, from: Data(note.value.utf8))
            return PendingJoin(id: join.id, name: DisplayName.sanitize(join.name), creatorID: join.creatorID, isStadium: isStadium)
        }
    }

    public func cancelJoin(_ join: PendingJoin) throws {
        let storage = try stored()
        let key = join.isStadium ? NoteKey.stadiumJoin(join.creatorID, join.id) : NoteKey.groupJoin(join.creatorID, join.id)
        guard let room: RoomInvitation = try storage.decodedNote(key) else { return }
        try storage.records.transaction {
            try storage.setNote(key, nil)
            guard var creator = try storage.contact(join.creatorID) else { return }
            let mayHaveArrived = try withdraw(join.isStadium ? room.stadiumRequest : room.groupRequest, to: creator, in: storage)
            if join.isStadium {
                if mayHaveArrived {
                    try resign(fromStadium: room.id, of: creator, in: storage)
                }
                if creator.kind != .direct, try storage.stadiumJoins(from: creator.id).isEmpty {
                    creator.isReAdding = false
                    try storage.save(creator)
                }
            } else if mayHaveArrived {
                try storage.setNote(NoteKey.cancelledJoin(creator.id, room.id), "1")
            }
        }
        if join.isStadium, let contact = try storage.contact(join.creatorID), !contact.hasSession,
           try isReleasable(join.creatorID, in: storage) {
            try storage.removeContact(join.creatorID)
        }
        flushRecipients()
        changeFeed.yield()
    }

    private func withdraw(_ request: String, to creator: ContactRecord, in storage: SessionStorage) throws -> Bool {
        let waiting = try storage.parcels(to: creator.id).filter { KotlinText.sameBytes($0.body, request) }
        var wasSealed = false
        for parcel in waiting {
            try storage.removeParcel(parcel.messageID, to: creator.id)
            if try storage.removeOutgoing(parcel.messageID, to: creator.id) { wasSealed = true }
        }
        return waiting.isEmpty || wasSealed
    }

    public func setMuted(contact id: String, _ isMuted: Bool) throws { try change(id) { $0.isMuted = isMuted } }
}

struct AdmissionWindow: Codable {
    static let length: Int64 = 7 * 24 * 60 * 60 * 1000

    let openedAt: Int64
    let closesAt: Int64
}

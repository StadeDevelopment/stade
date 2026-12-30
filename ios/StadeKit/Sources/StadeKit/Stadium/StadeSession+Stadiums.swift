import Foundation
import StadeCrypto
import StadeTor

extension StadeSession {
    public func createStadium(named name: String) throws -> String {
        let storage = try stored()
        let stadium = StadiumRecord(
            id: try newID(), name: try roomName(name), creatorID: storage.owner.id, isOwner: true, token: try newID(), createdAt: now()
        )
        try storage.save(stadium)
        changeFeed.yield()
        return stadium.id
    }

    public func stadium(_ id: String) throws -> StadiumSummary? {
        let storage = try stored()
        return try storage.stadium(id).map { try summary(of: $0, in: storage) }
    }

    public func subscribers(ofStadium id: String) throws -> Set<String> { Set(try stored().subscribers(of: id)) }

    public func stadiumMessages(_ id: String, newest limit: Int? = nil) throws -> [StadiumMessage] {
        let messages: [OpenMessage<StadiumMessageRecord>] = try stored().openMessages(.stadiumMessage, in: id, newest: limit)
        return messages.map {
            StadiumMessage(
                id: $0.record.id, stadiumID: id, isOutgoing: $0.record.isOutgoing, timestamp: $0.record.timestamp, content: $0.content
            )
        }.sorted { $0.timestamp < $1.timestamp }
    }

    public func stadiumInvitation(_ id: String, addresses: [String]) throws -> String {
        let storage = try stored()
        let stadium = try ownedStadium(id, in: storage)
        guard addresses.contains(where: { OnionPeerAddress($0) != nil }) else { throw RoomFailure.noAddress }
        let invitation = try Invitation.create(owner: storage.owner, addresses: addresses)
        let time = now()
        try storage.setNote(
            NoteKey.stadiumAdmission, encoding: AdmissionWindow(openedAt: time, closesAt: time + AdmissionWindow.length)
        )
        return RoomInvitation(id: id, name: stadium.name, token: stadium.token, creatorID: stadium.creatorID)
            .stadiumCode(after: invitation)
    }

    public func invite(_ contactIDs: [String], toStadium id: String, addresses: [String]) async throws {
        let code = try stadiumInvitation(id, addresses: addresses)
        let storage = try stored()
        try storage.records.transaction {
            for contactID in contactIDs {
                try queue(StadiumBody.invite(code: code).encoded, for: knownContact(contactID, in: storage), in: storage)
            }
        }
        flushRecipients()
    }

    public func joinStadium(_ code: String) async throws -> PendingJoin {
        let storage = try stored()
        let join = try storage.records.transaction { try beginJoining(code, in: storage) }
        flushRecipients()
        changeFeed.yield()
        return join
    }

    public func post(_ text: String, toStadium id: String) async throws {
        try post([.text(text)], toStadium: id)
    }

    public func post(_ content: OutgoingContent, toStadium id: String) async throws { try post([content], toStadium: id) }

    public func renameStadium(_ id: String, to name: String) throws {
        let storage = try stored()
        var stadium = try ownedStadium(id, in: storage)
        stadium.name = try roomName(name)
        try storage.save(stadium)
        changeFeed.yield()
    }

    public func setAbout(_ about: String, ofStadium id: String) async throws {
        let storage = try stored()
        var stadium = try ownedStadium(id, in: storage)
        stadium.about = StadiumBody.sanitizeAbout(about)
        try storage.records.transaction {
            try storage.save(stadium)
            _ = try tellSubscribers(of: id, .about(id: id, text: stadium.about), in: storage)
        }
        flushRecipients()
        changeFeed.yield()
    }

    public func deleteStadiumMessage(_ messageID: String, inStadium id: String) async throws {
        let storage = try stored()
        _ = try ownedStadium(id, in: storage)
        guard try storage.stadiumMessage(messageID, in: id) != nil else { throw RoomFailure.unknownMessage }
        try storage.records.transaction {
            try storage.removeStadiumMessage(messageID, in: id)
            _ = try tellSubscribers(of: id, .messageDeletion(id: id, messageID: messageID), in: storage)
        }
        flushRecipients()
        changeFeed.yield()
    }

    public func deleteStadium(_ id: String) async throws {
        let storage = try stored()
        _ = try ownedStadium(id, in: storage)
        try storage.records.transaction {
            let (messageID, contacts) = try tellSubscribers(of: id, .deletion(id: id), in: storage)
            for contact in contacts where contact.kind == .stadium {
                try bidFarewell(to: contact.id, with: messageID, forgets: false, in: storage)
            }
            try storage.removeStadium(id)
        }
        flushRecipients()
        changeFeed.yield()
    }

    public func leaveStadium(_ id: String) async throws {
        let storage = try stored()
        guard let stadium = try storage.stadium(id) else { throw RoomFailure.unknownRoom }
        guard !stadium.isOwner else { throw RoomFailure.ownerCannotLeave }
        try storage.records.transaction {
            try storage.removeStadium(id)
            if id == officialRoom?.id { try storage.setNote(NoteKey.official, "0") }
            guard let creator = try storage.contact(stadium.creatorID) else { return }
            try resign(fromStadium: id, of: creator, in: storage)
        }
        flushRecipients()
        changeFeed.yield()
    }

    func resign(fromStadium id: String, of creator: ContactRecord, in storage: SessionStorage) throws {
        let messageID = try newID()
        try queue(StadiumBody.leave(id: id).encoded, id: messageID, room: id, for: creator, in: storage)
        if try isReleasable(creator.id, in: storage) {
            try bidFarewell(to: creator.id, with: messageID, forgets: true, in: storage)
        }
    }

    public func refreshSubscriberCount(ofStadium id: String) async throws {
        let storage = try stored()
        guard let stadium = try storage.stadium(id), !stadium.isOwner, let creator = try storage.contact(stadium.creatorID) else { return }
        try storage.records.transaction {
            try queueOnce(StadiumBody.countRequest(id: id).encoded, room: id, for: creator, in: storage)
        }
        flushRecipients()
    }

    public func setMuted(stadium id: String, _ isMuted: Bool) throws {
        let storage = try stored()
        guard var stadium = try storage.stadium(id) else { throw RoomFailure.unknownRoom }
        stadium.isMuted = isMuted
        try storage.save(stadium)
        changeFeed.yield()
    }

    public func officialStadiumChoice() throws -> Bool? {
        let storage = try stored()
        if let choice = try storage.note(NoteKey.official) { return choice == "1" }
        guard let official = officialRoom, try storage.stadiums().contains(where: { $0.creatorID == official.creatorID }) else { return nil }
        try storage.setNote(NoteKey.official, "1")
        return true
    }

    public func chooseOfficialStadium(_ joins: Bool) async throws {
        try stored().setNote(NoteKey.official, joins ? "1" : "0")
        if joins { try await joinOfficialStadiumIfNeeded() }
    }

    public func joinOfficialStadiumIfNeeded() async throws {
        guard try officialStadiumChoice() == true else { return }
        guard let officialCode, let official = officialRoom else { throw RoomFailure.officialStadiumUnavailable }
        guard try stored().stadium(official.id) == nil else { return }
        do {
            _ = try await joinStadium(officialCode)
        } catch RoomFailure.ownInvitation {
            return
        }
    }

    private var officialRoom: RoomInvitation? { officialCode.flatMap(RoomInvitation.stadium)?.room }

    func stadiumSummaries(in storage: SessionStorage) throws -> [StadiumSummary] {
        try storage.stadiums().map { try summary(of: $0, in: storage) }.sorted { $0.lastActivity > $1.lastActivity }
    }

    private func summary(of stadium: StadiumRecord, in storage: SessionStorage) throws -> StadiumSummary {
        let last = try storage.latestBrief(of: StadiumMessageRecord.self, in: stadium.id)
        return StadiumSummary(
            id: stadium.id, name: DisplayName.sanitize(stadium.name), creatorID: stadium.creatorID, isOwner: stadium.isOwner,
            isMuted: stadium.isMuted, isOfficial: officialRoom?.creatorID == stadium.creatorID,
            subscriberCount: stadium.isOwner ? Int64(try storage.subscribers(of: stadium.id).count) : stadium.count,
            about: stadium.about, preview: last?.preview,
            lastActivity: last?.timestamp ?? stadium.createdAt, createdAt: stadium.createdAt
        )
    }

    private func ownedStadium(_ id: String, in storage: SessionStorage) throws -> StadiumRecord {
        guard let stadium = try storage.stadium(id) else { throw RoomFailure.unknownRoom }
        guard stadium.isOwner else { throw RoomFailure.notCreator }
        return stadium
    }

    private func beginJoining(_ code: String, in storage: SessionStorage) throws -> PendingJoin {
        guard let (handshake, room) = RoomInvitation.stadium(code), !room.id.isEmpty else { throw RoomFailure.notAnInvitation }
        let invitation: Invitation
        switch Invitation.parse(handshake) {
        case .failure(let failure): throw RoomFailure.invalidInvitation(failure)
        case .success(let parsed): invitation = parsed
        }
        guard invitation.identity.signing != storage.owner.signing.publicKey else { throw RoomFailure.ownInvitation }
        guard room.creatorID == invitation.stadeID else { throw RoomFailure.notAnInvitation }
        guard try storage.stadium(room.id) == nil else { throw RoomFailure.alreadyJoined(room.id) }
        let known = try storage.contact(invitation.stadeID)
        guard known != nil || !invitation.addresses.isEmpty else { throw RoomFailure.noAddress }
        guard known?.identity.isSamePerson(as: invitation.identity) ?? true else { throw ProtocolFailure.identityMismatch }
        var creator = known ?? ContactRecord(
            id: invitation.stadeID, nickname: DisplayName.sanitize(invitation.nickname), identity: invitation.identity,
            addresses: [], createdAt: now(), kind: .stadium
        )
        creator.addresses = AddressSharing.merged(creator.addresses, fresh: invitation.addresses)
        creator.isReAdding = !hasConfirmedLink(to: creator.id)
        try storage.save(creator)
        try storage.setForgotten(creator.id, false)
        try storage.setNote(NoteKey.farewell(creator.id), nil)
        try storage.setNote(NoteKey.stadiumJoin(creator.id, room.id), encoding: room)
        try queueOnce(room.stadiumRequest, room: room.id, for: creator, in: storage)
        return PendingJoin(id: room.id, name: DisplayName.sanitize(room.name), creatorID: creator.id, isStadium: true)
    }

    public func post(_ contents: [OutgoingContent], toStadium id: String, clearingDraft: Bool = false) throws {
        guard !contents.isEmpty else { throw MessageFailure.empty }
        let storage = try stored(), time = now()
        _ = try ownedStadium(id, in: storage)
        let count = Int64(try storage.subscribers(of: id).count)
        try storage.records.transaction {
            for (index, content) in contents.enumerated() {
                let messageID = try newID(), sentAt = time + Int64(index), body = content.body
                try storage.save(StadiumMessageRecord(id: messageID, stadiumID: id, body: body, timestamp: sentAt, isOutgoing: true))
                _ = try tellSubscribers(of: id, .message(id: id, count: count, body: body), id: messageID, at: sentAt, in: storage)
            }
            if clearingDraft { try storage.change(chat: id) { $0.draft = nil } }
        }
        flushRecipients()
        changeFeed.yield()
    }

    private func tellSubscribers(
        of stadiumID: String, _ body: StadiumBody, id: String? = nil, at time: Int64? = nil, in storage: SessionStorage
    ) throws -> (messageID: String, contacts: [ContactRecord]) {
        let messageID = try id ?? newID(), time = time ?? now()
        try checkLength(of: body.encoded)
        let contacts = try storage.subscribers(of: stadiumID).compactMap { try storage.contact($0) }
        for contact in contacts { try queue(body.encoded, id: messageID, at: time, room: stadiumID, for: contact, in: storage) }
        return (messageID, contacts)
    }

    func greetInStadiums(_ contact: ContactRecord, in storage: SessionStorage) throws {
        for stadium in try storage.stadiums() {
            if stadium.isOwner {
                guard try storage.isSubscriber(contact.id, of: stadium.id) else { continue }
                let count = try storage.recountSubscribers(of: stadium)
                try queueOnce(StadiumBody.count(id: stadium.id, count: count).encoded, room: stadium.id, for: contact, in: storage)
                if !KotlinText.trimmed(stadium.about).isEmpty {
                    try queueOnce(StadiumBody.about(id: stadium.id, text: stadium.about).encoded, room: stadium.id, for: contact, in: storage)
                }
            } else if stadium.creatorID == contact.id {
                try queueOnce(StadiumBody.countRequest(id: stadium.id).encoded, room: stadium.id, for: contact, in: storage)
            }
        }
        for join in try storage.stadiumJoins(from: contact.id) {
            try queueOnce(join.stadiumRequest, room: join.id, for: contact, in: storage)
        }
    }

    func applyStadium(
        _ body: StadiumBody, _ envelope: MessageEnvelope, from contact: ContactRecord, in storage: SessionStorage
    ) throws {
        func owned(_ id: String) throws -> StadiumRecord? { try storage.stadium(id).flatMap { $0.isOwner ? $0 : nil } }
        func followed(_ id: String) throws -> StadiumRecord? {
            try storage.stadium(id).flatMap { !$0.isOwner && $0.creatorID == contact.id ? $0 : nil }
        }
        switch body {
        case .join(let request):
            guard let stadium = try owned(request.id), !stadium.token.isEmpty, KotlinText.sameBytes(stadium.token, request.token) else {
                if try isReleasable(contact.id, in: storage) { release(subscriber: contact.id) }
                return
            }
            try storage.addSubscriber(contact.id, to: stadium.id)
            let count = try storage.recountSubscribers(of: stadium)
            let welcome = StadiumBody.welcome(id: stadium.id, count: count, name: stadium.name)
            try queueAutomatically(welcome.encoded, room: stadium.id, for: contact, in: storage)
        case .welcome(let id, let count, let name):
            let isPending = try storage.note(NoteKey.stadiumJoin(contact.id, id)) != nil
            if var stadium = try storage.stadium(id) {
                guard !stadium.isOwner, stadium.creatorID == contact.id else { return }
                stadium.count = max(count, 0)
                try storage.save(stadium)
            } else {
                guard isPending else { return }
                try storage.save(StadiumRecord(
                    id: id, name: name, creatorID: contact.id, isOwner: false, token: "", count: max(count, 0), createdAt: now()
                ))
                announce(.stadiumJoined(id: id, name: DisplayName.sanitize(name)))
            }
            if isPending { try storage.setNote(NoteKey.stadiumJoin(contact.id, id), nil) }
        case .message(let id, let count, let text):
            guard var stadium = try followed(id), try storage.stadiumMessage(envelope.messageID, in: id) == nil else { return }
            try storage.save(StadiumMessageRecord(
                id: envelope.messageID, stadiumID: id, body: text, timestamp: arrival(of: envelope.timestamp), isOutgoing: false
            ))
            stadium.count = max(count, 0)
            try storage.save(stadium)
            try unarchiveIfWanted(id, in: storage)
            announce(.stadiumMessage(id: id))
        case .leave(let id):
            guard let stadium = try owned(id) else { return }
            try storage.removeSubscriber(contact.id, of: id)
            try storage.recountSubscribers(of: stadium)
            if try isReleasable(contact.id, in: storage) { release(subscriber: contact.id) }
        case .deletion(let id):
            guard let stadium = try followed(id) else { return }
            try storage.removeStadium(id)
            announce(.stadiumDeleted(id: id, name: DisplayName.sanitize(stadium.name)))
            if try isReleasable(contact.id, in: storage) { release(subscriber: contact.id) }
        case .messageDeletion(let id, let messageID):
            guard try followed(id) != nil else { return }
            try storage.removeStadiumMessage(messageID, in: id)
        case .invite(let code):
            guard contact.kind == .direct, let join = try? beginJoining(code, in: storage) else { return }
            announce(.stadiumInvited(id: join.id, name: join.name))
        case .count(let id, let count):
            guard var stadium = try followed(id), stadium.count != count else { return }
            stadium.count = count
            try storage.save(stadium)
        case .countRequest(let id):
            guard let stadium = try owned(id), try storage.isSubscriber(contact.id, of: id) else { return }
            let count = try storage.recountSubscribers(of: stadium)
            try queueAutomatically(StadiumBody.count(id: id, count: count).encoded, room: id, for: contact, in: storage)
        case .about(let id, let text):
            guard var stadium = try followed(id), stadium.about != text else { return }
            stadium.about = text
            try storage.save(stadium)
        }
    }
}

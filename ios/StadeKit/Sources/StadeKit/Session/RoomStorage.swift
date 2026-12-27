import Foundation

struct GroupRecord: Codable, Equatable {
    let id: String
    let name: String
    var token: String
    let creatorID: String
    let createdAt: Int64
    var epoch: Int64 = 0
    var isMuted = false
    var unread = 0
}

struct GroupMemberRecord: Codable, Equatable {
    let groupID: String
    let id: String
    var nickname = ""
    var signing: Data?
    var dsa: Data?

    var entry: GroupRoster.Entry? {
        guard let signing, let dsa else { return nil }
        return GroupRoster.Entry(memberID: id, nickname: nickname, signing: signing, dsa: dsa)
    }
}

struct GroupRemovalRecord: Codable, Equatable {
    let groupID: String
    let memberID: String
    let epoch: Int64
}

struct GroupMessageRecord: Codable, Equatable, RoomMessageRecord {
    let id: String
    let groupID: String
    let senderID: String
    let body: String
    let timestamp: Int64
    let isOutgoing: Bool
    var reactions = [Reaction]()
    var deliveredTo = [String]()
}

struct StadiumRecord: Codable, Equatable {
    let id: String
    var name: String
    let creatorID: String
    let isOwner: Bool
    let token: String
    var count: Int64 = 0
    let createdAt: Int64
    var isMuted = false
    var about = ""
}

struct StadiumMemberRecord: Codable, Equatable {
    let stadiumID: String
    let contactID: String
}

struct StadiumMessageRecord: Codable, Equatable, RoomMessageRecord {
    let id: String
    let stadiumID: String
    let body: String
    let timestamp: Int64
    let isOutgoing: Bool
}

struct NoteRecord: Codable, Equatable {
    let key: String
    let value: String
}

struct ParcelRecord: Codable, Equatable {
    let contactID: String
    let messageID: String
    let timestamp: Int64
    let body: String
    var roomID: String?
    var isAutomatic = false
}

enum NoteKey {
    static let forgotten = "forgotten"
    static let official = "official"
    static let stadiumAdmission = "stadium.admission"
    static let groupJoins = "group.join|"
    static let stadiumJoins = "stadium.join|"
    static func groupJoin(_ creatorID: String, _ id: String) -> String { groupJoins + creatorID + "|" + id }
    static func stadiumJoin(_ creatorID: String, _ id: String) -> String { stadiumJoins + creatorID + "|" + id }
    static func cancelledJoin(_ creatorID: String, _ id: String) -> String { "group.cancelled|" + creatorID + "|" + id }
    static func farewell(_ contactID: String) -> String { "stadium.farewell|" + contactID }
}

extension SessionStorage {
    func note(_ key: String) throws -> String? {
        let note: NoteRecord? = try value(.note, id: key)
        return note?.value
    }

    func setNote(_ key: String, _ value: String?) throws {
        guard let value else { return try records.delete(.note, id: key) }
        try put(.note, id: key, NoteRecord(key: key, value: value))
    }

    func notes() throws -> [NoteRecord] { try values(.note) }

    func decodedNote<Value: Decodable>(_ key: String) throws -> Value? {
        try note(key).map { try JSONDecoder().decode(Value.self, from: Data($0.utf8)) }
    }

    func setNote(_ key: String, encoding value: some Encodable) throws {
        try setNote(key, String(decoding: JSONEncoder().encode(value), as: UTF8.self))
    }

    var forgotten: Set<String> { get throws { try decodedNote(NoteKey.forgotten) ?? [] } }

    func setForgotten(_ id: String, _ isForgotten: Bool) throws {
        var known = try forgotten
        guard isForgotten ? known.insert(id).inserted : known.remove(id) != nil else { return }
        try setNote(NoteKey.forgotten, encoding: known)
    }

    func groupJoins(from creatorID: String) throws -> [RoomInvitation] { try joins(NoteKey.groupJoin(creatorID, "")) }
    func stadiumJoins(from creatorID: String) throws -> [RoomInvitation] { try joins(NoteKey.stadiumJoin(creatorID, "")) }

    private func joins(_ prefix: String) throws -> [RoomInvitation] {
        try notes().filter { $0.key.hasPrefix(prefix) }.map { try JSONDecoder().decode(RoomInvitation.self, from: Data($0.value.utf8)) }
    }

    private static let maximumJoins = 32

    func startGroupJoin(_ room: RoomInvitation) throws {
        try setNote(NoteKey.cancelledJoin(room.creatorID, room.id), nil)
        try setNote(NoteKey.groupJoin(room.creatorID, room.id), nil)
        for oldest in try groupJoins(from: room.creatorID).dropLast(Self.maximumJoins - 1) {
            try setNote(NoteKey.groupJoin(room.creatorID, oldest.id), nil)
        }
        try setNote(NoteKey.groupJoin(room.creatorID, room.id), encoding: room)
    }

    func groups() throws -> [GroupRecord] { try values(.group) }
    func group(_ id: String) throws -> GroupRecord? { try value(.group, id: id) }
    func save(_ group: GroupRecord) throws { try put(.group, id: group.id, group) }

    func members(of groupID: String) throws -> [GroupMemberRecord] { try values(.groupMember, parent: groupID) }

    func member(_ id: String, of groupID: String) throws -> GroupMemberRecord? {
        try value(.groupMember, id: Self.join(groupID, id))
    }

    func save(_ member: GroupMemberRecord) throws {
        try put(.groupMember, id: Self.join(member.groupID, member.id), parent: member.groupID, member)
    }

    func isMember(_ id: String, of groupID: String) throws -> Bool {
        try records.contains(.groupMember, id: Self.join(groupID, id))
    }

    func groups(with memberID: String) throws -> [GroupRecord] { try groups().filter { try isMember(memberID, of: $0.id) } }

    func addMember(_ id: String, to groupID: String) throws {
        guard try !isMember(id, of: groupID) else { return }
        try save(GroupMemberRecord(groupID: groupID, id: id))
    }

    @discardableResult
    func setIdentity(_ entry: GroupRoster.Entry, in groupID: String) throws -> Bool {
        guard entry.isAuthentic else { return false }
        var member = try member(entry.memberID, of: groupID) ?? GroupMemberRecord(groupID: groupID, id: entry.memberID)
        if let signing = member.signing, let dsa = member.dsa, signing != entry.signing || dsa != entry.dsa { return false }
        let announced = GroupRoster.sanitize(entry.nickname)
        if !KotlinText.trimmed(announced).isEmpty { member.nickname = announced }
        member.signing = entry.signing
        member.dsa = entry.dsa
        try save(member)
        return true
    }

    func removeMember(_ id: String, of groupID: String) throws {
        try records.delete(.groupMember, id: Self.join(groupID, id))
        for parcel in try parcels(to: id) where parcel.roomID == groupID && parcel.isAutomatic { try discardUnsealed(parcel) }
    }

    func removals(in groupID: String) throws -> [GroupRemovalRecord] { try values(.groupRemoval, parent: groupID) }

    func removal(of memberID: String, in groupID: String) throws -> GroupRemovalRecord? {
        try value(.groupRemoval, id: Self.join(groupID, memberID))
    }

    func save(_ removal: GroupRemovalRecord) throws {
        try put(.groupRemoval, id: Self.join(removal.groupID, removal.memberID), parent: removal.groupID, removal)
    }

    func clearRemoval(of memberID: String, in groupID: String) throws {
        try records.delete(.groupRemoval, id: Self.join(groupID, memberID))
    }

    func groupMessages(in groupID: String, newest limit: Int? = nil) throws -> [GroupMessageRecord] {
        try values(.groupMessage, parent: groupID, newest: limit)
    }

    func groupMessage(_ id: String) throws -> GroupMessageRecord? { try value(.groupMessage, id: id) }

    func save(_ message: GroupMessageRecord) throws {
        try save(message, id: message.id, parent: message.groupID)
    }

    func removeGroupMessage(_ id: String, in groupID: String) throws {
        guard let message = try groupMessage(id), message.groupID == groupID else { return }
        try records.delete(.groupMessage, id: id)
        try clearChatData(ofMessage: id, in: groupID)
        for member in try members(of: groupID) {
            for parcel in try parcels(to: member.id) where parcel.messageID == id && parcel.isAutomatic { try discardUnsealed(parcel) }
        }
        if !message.isOutgoing, var group = try group(groupID) {
            group.unread = min(group.unread, try receivedCount(of: GroupMessageRecord.self, in: groupID))
            try save(group)
        }
    }

    func removeGroup(_ id: String) throws {
        for member in try members(of: id) {
            for parcel in try parcels(to: member.id) where parcel.roomID == id && parcel.isAutomatic { try discardUnsealed(parcel) }
        }
        for kind in [RecordKind.groupMember, .groupRemoval, .groupMessage, .appliedFrame] { try records.deleteAll(kind, parent: id) }
        try records.delete(.group, id: id)
        try clearChatData(of: id)
    }

    func isApplied(_ frame: GroupFrame) throws -> Bool { try records.contains(.appliedFrame, id: Self.key(of: frame)) }

    func markApplied(_ frame: GroupFrame, at time: Int64) throws {
        let id = Self.key(of: frame)
        try put(.appliedFrame, id: id, parent: frame.groupID, ProcessedRecord(id: id, time: time))
    }

    func pruneAppliedFrames(before time: Int64) throws {
        for group in try groups() {
            let known: [ProcessedRecord] = try values(.appliedFrame, parent: group.id)
            for record in known where record.time < time { try records.delete(.appliedFrame, id: record.id) }
        }
    }

    func appliedFrames(in groupID: String) throws -> [ProcessedRecord] { try values(.appliedFrame, parent: groupID) }

    func restore(_ applied: ProcessedRecord, in groupID: String) throws {
        try put(.appliedFrame, id: applied.id, parent: groupID, applied)
    }

    private static func key(of frame: GroupFrame) -> String { [frame.groupID, frame.senderID, frame.messageID].joined(separator: "|") }

    func stadiums() throws -> [StadiumRecord] { try values(.stadium) }
    func stadium(_ id: String) throws -> StadiumRecord? { try value(.stadium, id: id) }
    func save(_ stadium: StadiumRecord) throws { try put(.stadium, id: stadium.id, stadium) }

    func subscribers(of stadiumID: String) throws -> [String] {
        let members: [StadiumMemberRecord] = try values(.stadiumMember, parent: stadiumID)
        return members.map(\.contactID)
    }

    func isSubscriber(_ contactID: String, of stadiumID: String) throws -> Bool {
        try records.contains(.stadiumMember, id: Self.join(stadiumID, contactID))
    }

    func addSubscriber(_ contactID: String, to stadiumID: String) throws {
        try put(
            .stadiumMember, id: Self.join(stadiumID, contactID), parent: stadiumID,
            StadiumMemberRecord(stadiumID: stadiumID, contactID: contactID)
        )
    }

    func removeSubscriber(_ contactID: String, of stadiumID: String) throws {
        try records.delete(.stadiumMember, id: Self.join(stadiumID, contactID))
    }

    @discardableResult
    func recountSubscribers(of stadium: StadiumRecord) throws -> Int64 {
        var counted = stadium
        counted.count = Int64(try subscribers(of: stadium.id).count)
        if counted != stadium { try save(counted) }
        return counted.count
    }

    func stadiumMessages(in stadiumID: String, newest limit: Int? = nil) throws -> [StadiumMessageRecord] {
        try values(.stadiumMessage, parent: stadiumID, newest: limit)
    }

    func stadiumMessage(_ id: String, in stadiumID: String) throws -> StadiumMessageRecord? {
        try value(.stadiumMessage, id: Self.join(stadiumID, id))
    }

    func save(_ message: StadiumMessageRecord) throws {
        try save(message, id: Self.join(message.stadiumID, message.id), parent: message.stadiumID)
    }

    func removeStadiumMessage(_ id: String, in stadiumID: String) throws {
        try records.delete(.stadiumMessage, id: Self.join(stadiumID, id))
        try clearChatData(ofMessage: id, in: stadiumID)
    }

    func removeStadium(_ id: String) throws {
        for kind in [RecordKind.stadiumMember, .stadiumMessage] { try records.deleteAll(kind, parent: id) }
        try records.delete(.stadium, id: id)
        try clearChatData(of: id)
    }

    func parcels(to contactID: String) throws -> [ParcelRecord] { try values(.parcel, parent: contactID) }

    func hasParcel(_ messageID: String, to contactID: String) throws -> Bool {
        try records.contains(.parcel, id: Self.join(contactID, messageID))
    }

    func save(_ parcel: ParcelRecord) throws {
        try put(.parcel, id: Self.join(parcel.contactID, parcel.messageID), parent: parcel.contactID, parcel)
    }

    func removeParcel(_ messageID: String, to contactID: String) throws {
        try records.delete(.parcel, id: Self.join(contactID, messageID))
    }

    private func discardUnsealed(_ parcel: ParcelRecord) throws {
        guard try !records.contains(.outgoing, id: Self.join(parcel.contactID, parcel.messageID)) else { return }
        try removeParcel(parcel.messageID, to: parcel.contactID)
    }

    func isInStadium(with contactID: String) throws -> Bool {
        try stadiums().contains { try $0.creatorID == contactID || $0.isOwner && isSubscriber(contactID, of: $0.id) }
    }

    func isNeeded(_ contactID: String) throws -> Bool {
        try isInStadium(with: contactID) || !stadiumJoins(from: contactID).isEmpty || !groups(with: contactID).isEmpty
    }

    func hideContact(_ contact: ContactRecord) throws {
        try records.transaction {
            for parcel in try parcels(to: contact.id) where parcel.roomID == nil {
                try removeParcel(parcel.messageID, to: contact.id)
                _ = try removeOutgoing(parcel.messageID, to: contact.id)
            }
            for message in try briefs(of: ChatMessage.self, in: contact.id) { try removeMessage(message.id, with: contact.id) }
            for session in try vanishSessions(with: contact.id) { try endVanishSession(session) }
            var hidden = contact
            hidden.kind = .hidden
            hidden.unread = 0
            try save(hidden)
            try clearChatData(of: contact.id)
        }
    }
}

import Foundation
import StadeCrypto

extension SessionStorage {
    func export(to writer: BackupWriter) throws {
        func append(_ kind: RecordKind, _ value: some Encodable) throws { try writer.append(kind, value) }
        guard var identity = try records.get(.identity, id: Self.identityID) else { throw StoreFailure.damaged }
        defer { identity.erase() }
        try writer.append(BackupItem(kind: .identity, contents: identity))
        try append(.settings, try settings)
        if var seed = try records.get(.onion, id: Self.onionID) {
            defer { seed.erase() }
            try writer.append(BackupItem(kind: .onion, contents: seed))
        }
        try exportChatData { try writer.append(BackupItem(kind: $0, contents: $1)) }
        for var contact in try contacts() {
            contact.hasSession = false
            try append(.contact, contact)
            for var message in try messages(with: contact.id) where message.belongsInBackup {
                if message.state == .sealed { message.state = .waitingForSession }
                try append(.message, message)
            }
            for record in try processed(from: contact.id) {
                try append(.processed, BackupProcessed(contactID: contact.id, record: record))
            }
            for parcel in try parcels(to: contact.id) { try append(.parcel, parcel) }
        }
        try exportRooms(to: writer)
    }

    private func exportRooms(to writer: BackupWriter) throws {
        func append(_ kind: RecordKind, _ value: some Encodable) throws { try writer.append(kind, value) }
        for note in try notes() where note.key != NoteKey.stadiumAdmission { try append(.note, note) }
        for group in try groups() {
            try append(.group, group)
            for member in try members(of: group.id) { try append(.groupMember, member) }
            for removal in try removals(in: group.id) { try append(.groupRemoval, removal) }
            for message in try groupMessages(in: group.id) { try append(.groupMessage, message) }
            for frame in try appliedFrames(in: group.id) { try append(.appliedFrame, BackupAppliedFrame(groupID: group.id, record: frame)) }
        }
        for stadium in try stadiums() {
            try append(.stadium, stadium)
            for contactID in try subscribers(of: stadium.id) where try contact(contactID) != nil {
                try append(.stadiumMember, StadiumMemberRecord(stadiumID: stadium.id, contactID: contactID))
            }
            for message in try stadiumMessages(in: stadium.id) { try append(.stadiumMessage, message) }
        }
    }

    static func restore(from reader: BackupReader, into records: RecordStore) throws -> SessionStorage {
        guard let first = try reader.item(), first.kind == .identity else { throw BackupFailure.damaged }
        try records.put(.identity, id: identityID, first.contents)
        let storage = try SessionStorage(records: records)
        do {
            var known = Set<String>()
            var rooms = Set<String>()
            while let item = try reader.item() {
                switch item.kind {
                case .settings:
                    var settings = try item.decoded(as: SessionSettings.self)
                    settings.invitationsOpenUntil = 0
                    settings.allowsLocalConnections = false
                    guard SessionSettings.autoLockOptions.contains(settings.autoLockSeconds) else { throw BackupFailure.damaged }
                    try storage.save(settings)
                case .onion:
                    guard item.contents.count == onionSeedLength else { throw BackupFailure.damaged }
                    try records.put(.onion, id: onionID, item.contents)
                case .contact:
                    var contact = try item.decoded(as: ContactRecord.self)
                    contact.hasSession = false
                    let derived = try StadeID.derive(signingKey: contact.identity.signing, dsaKey: contact.identity.dsa)
                    guard derived == contact.id, contact.id != storage.owner.id else { throw BackupFailure.damaged }
                    known.insert(contact.id)
                    try storage.save(contact)
                case .message:
                    let message = try item.decoded(as: ChatMessage.self)
                    guard known.contains(message.contactID), message.belongsInBackup, message.state != .sealed
                    else { throw BackupFailure.damaged }
                    try storage.save(message)
                case .processed:
                    let entry = try item.decoded(as: BackupProcessed.self)
                    guard known.contains(entry.contactID) else { throw BackupFailure.damaged }
                    try storage.restore(entry.record, from: entry.contactID)
                case .parcel, .note, .group, .groupMember, .groupRemoval, .groupMessage, .appliedFrame, .stadium, .stadiumMember,
                     .stadiumMessage:
                    try storage.restoreRoom(item, contacts: known, rooms: &rooms)
                case .sticker, .stickerPack, .chat, .scheduled, .star, .profile, .linkPreview, .wallpaper, .avatar:
                    try storage.restoreChatData(item)
                case .check, .identity, .session, .outgoing, .vanishing:
                    throw BackupFailure.damaged
                }
            }
            return storage
        } catch {
            storage.owner.erase()
            throw error
        }
    }

    private func restoreRoom(_ item: BackupItem, contacts: Set<String>, rooms: inout Set<String>) throws {
        func require(_ isValid: Bool) throws { guard isValid else { throw BackupFailure.damaged } }
        switch item.kind {
        case .parcel:
            let parcel = try item.decoded(as: ParcelRecord.self)
            try require(contacts.contains(parcel.contactID))
            try save(parcel)
        case .note:
            let note = try item.decoded(as: NoteRecord.self)
            try require(note.key != NoteKey.stadiumAdmission)
            try setNote(note.key, note.value)
        case .group:
            let group = try item.decoded(as: GroupRecord.self)
            try require(group.epoch >= 0 && rooms.insert(group.id).inserted)
            try save(group)
        case .groupMember:
            let member = try item.decoded(as: GroupMemberRecord.self)
            let isBare = member.signing == nil && member.dsa == nil
            try require(rooms.contains(member.groupID) && (member.entry?.isAuthentic ?? isBare))
            try save(member)
        case .groupRemoval:
            let removal = try item.decoded(as: GroupRemovalRecord.self)
            try require(rooms.contains(removal.groupID))
            try save(removal)
        case .groupMessage:
            let message = try item.decoded(as: GroupMessageRecord.self)
            try require(rooms.contains(message.groupID))
            try save(message)
        case .appliedFrame:
            let frame = try item.decoded(as: BackupAppliedFrame.self)
            try require(rooms.contains(frame.groupID) && frame.record.id.hasPrefix(frame.groupID + "|"))
            try restore(frame.record, in: frame.groupID)
        case .stadium:
            let stadium = try item.decoded(as: StadiumRecord.self)
            try require(stadium.isOwner == (stadium.creatorID == owner.id) && rooms.insert(stadium.id).inserted)
            try save(stadium)
        case .stadiumMember:
            let member = try item.decoded(as: StadiumMemberRecord.self)
            try require(rooms.contains(member.stadiumID) && contacts.contains(member.contactID))
            try addSubscriber(member.contactID, to: member.stadiumID)
        case .stadiumMessage:
            let message = try item.decoded(as: StadiumMessageRecord.self)
            try require(rooms.contains(message.stadiumID))
            try save(message)
        default:
            throw BackupFailure.damaged
        }
    }
}

struct BackupProcessed: Codable {
    let contactID: String
    let record: ProcessedRecord
}

struct BackupAppliedFrame: Codable {
    let groupID: String
    let record: ProcessedRecord
}

private extension BackupWriter {
    func append(_ kind: RecordKind, _ value: some Encodable) throws {
        try append(BackupItem(kind: kind, contents: JSONEncoder().encode(value)))
    }
}

private extension BackupItem {
    func decoded<Value: Decodable>(as type: Value.Type) throws -> Value {
        guard let value = try? JSONDecoder().decode(type, from: contents) else { throw BackupFailure.damaged }
        return value
    }
}

private extension ChatMessage {
    var belongsInBackup: Bool {
        guard vanishing == nil else { return false }
        guard isOutgoingControl else { return true }
        if case .reaction = ControlBody(body) { return true }
        return false
    }
}

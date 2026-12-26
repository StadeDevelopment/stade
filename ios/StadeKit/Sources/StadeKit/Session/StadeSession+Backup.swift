import Foundation
import StadeCrypto

extension SessionStorage {
    func export(to writer: BackupWriter) throws {
        func append(_ kind: RecordKind, _ value: some Encodable) throws {
            try writer.append(BackupItem(kind: kind, contents: JSONEncoder().encode(value)))
        }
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
        }
    }

    static func restore(from reader: BackupReader, into records: RecordStore) throws -> SessionStorage {
        guard let first = try reader.item(), first.kind == .identity else { throw BackupFailure.damaged }
        try records.put(.identity, id: identityID, first.contents)
        let storage = try SessionStorage(records: records)
        do {
            var known = Set<String>()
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
}

struct BackupProcessed: Codable {
    let contactID: String
    let record: ProcessedRecord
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

import Foundation
import StadeCrypto

final class SessionStorage {
    let records: RecordStore
    let owner: LocalIdentity
    let openRoom = OpenRoom()

    static let identityID = "owner"
    static let onionID = "onion"
    static let onionSeedLength = 32
    private static let settingsID = "settings"
    private static let processedRetention: Int64 = 30 * 24 * 60 * 60 * 1000

    init(records: RecordStore) throws {
        self.records = records
        guard let contents = try records.get(.identity, id: Self.identityID) else { throw StoreFailure.damaged }
        let stored = try JSONDecoder().decode(IdentityRecord.self, from: contents)
        func pair(_ publicKey: Data, _ privateKey: Data) -> CoreKeyPair {
            CoreKeyPair(publicKey: publicKey, privateKey: SecretBytes(copying: privateKey))
        }
        owner = try LocalIdentity(
            nickname: stored.nickname,
            createdAt: stored.createdAt,
            signing: pair(stored.publicIdentity.signing, stored.signingPrivate),
            handshake: pair(stored.publicIdentity.handshake, stored.handshakePrivate),
            kem: pair(stored.publicIdentity.kem, stored.kemPrivate),
            dsa: pair(stored.publicIdentity.dsa, stored.dsaPrivate)
        )
    }

    static func save(_ owner: LocalIdentity, in records: RecordStore) throws {
        func copy(_ pair: CoreKeyPair) throws -> Data { try pair.privateKey.withData { $0.from(0) } }
        var contents = try JSONEncoder().encode(IdentityRecord(
            nickname: owner.nickname, createdAt: owner.createdAt, publicIdentity: owner.publicIdentity,
            signingPrivate: copy(owner.signing), handshakePrivate: copy(owner.handshake),
            kemPrivate: copy(owner.kem), dsaPrivate: copy(owner.dsa)
        ))
        defer { contents.erase() }
        try records.put(.identity, id: identityID, contents)
    }

    func erase() {
        openRoom.close()
        owner.erase()
        records.erase()
    }

    var settings: SessionSettings {
        get throws { try value(.settings, id: Self.settingsID) ?? SessionSettings() }
    }

    func save(_ settings: SessionSettings) throws { try put(.settings, id: Self.settingsID, settings) }

    func contacts() throws -> [ContactRecord] { try values(.contact) }
    func contact(_ id: String) throws -> ContactRecord? { try value(.contact, id: id) }
    func save(_ contact: ContactRecord) throws { try put(.contact, id: contact.id, contact) }

    func ratchet(for contact: ContactRecord) throws -> DoubleRatchet? {
        guard contact.hasSession, let session: SessionRecord = try value(.session, id: contact.id) else { return nil }
        guard let ratchet = DoubleRatchet(snapshot: session.ratchet) else { throw StoreFailure.damaged }
        return ratchet
    }

    func save(_ ratchet: DoubleRatchet, for contactID: String) throws {
        try put(.session, id: contactID, SessionRecord(ratchet: ratchet.snapshot))
    }

    func messages(with contactID: String, newest limit: Int? = nil) throws -> [ChatMessage] {
        try values(.message, parent: contactID, newest: limit)
    }

    func lastVisibleMessage(with contactID: String) throws -> ChatMessage? {
        var depth = 1
        while true {
            let messages = try messages(with: contactID, newest: depth)
            if let last = messages.last(where: { !$0.isOutgoingControl }) { return last }
            guard messages.count == depth else { return nil }
            depth *= 4
        }
    }

    func message(_ id: String, with contactID: String) throws -> ChatMessage? {
        try value(.message, id: Self.join(contactID, id))
    }

    func save(_ message: ChatMessage) throws {
        try put(.message, id: Self.join(message.contactID, message.id), parent: message.contactID, message)
    }

    func removeMessage(_ id: String, with contactID: String) throws {
        try records.delete(.message, id: Self.join(contactID, id))
        try records.delete(.outgoing, id: Self.join(contactID, id))
        try removeMarks(of: id, in: contactID)
    }

    func vanishSessions(with contactID: String) throws -> [VanishSession] {
        try vanishSessions().filter { $0.contactID == contactID }.sorted { $0.startedAt > $1.startedAt }
    }

    func save(_ session: VanishSession) throws {
        try put(.vanishing, id: Self.join(session.contactID, session.id), session)
    }

    func endVanishSession(_ session: VanishSession) throws {
        let messages = try messages(with: session.contactID)
        let ended = messages.filter { $0.vanishing?.sessionID == session.id }
        for message in ended { try removeMessage(message.id, with: session.contactID) }
        try records.delete(.vanishing, id: Self.join(session.contactID, session.id))
        let received = messages.count { !$0.isOutgoing } - ended.count { !$0.isOutgoing }
        if var contact = try contact(session.contactID), contact.unread > received {
            contact.unread = received
            try save(contact)
        }
    }

    func endExpiredVanishSessions(now: Int64) throws {
        let expired = try vanishSessions().filter { now >= $0.deadline }
        guard !expired.isEmpty else { return }
        try records.transaction { for session in expired { try endVanishSession(session) } }
    }

    private func vanishSessions() throws -> [VanishSession] { try values(.vanishing) }

    func outgoing(to contactID: String) throws -> [OutgoingRecord] { try values(.outgoing, parent: contactID) }

    func nextOutgoing(to contactID: String, after sequence: Int64) throws -> (sequence: Int64, record: OutgoingRecord)? {
        try records.next(.outgoing, parent: contactID, after: sequence)
            .map { ($0.sequence, try JSONDecoder().decode(OutgoingRecord.self, from: $0.contents)) }
    }

    func save(_ outgoing: OutgoingRecord, to contactID: String) throws {
        try put(.outgoing, id: Self.join(contactID, outgoing.messageID), parent: contactID, outgoing)
    }

    func removeOutgoing(_ messageID: String, to contactID: String) throws -> Bool {
        let id = Self.join(contactID, messageID)
        guard try records.contains(.outgoing, id: id) else { return false }
        try records.delete(.outgoing, id: id)
        return true
    }

    func removeAllOutgoing(to contactID: String) throws { try records.deleteAll(.outgoing, parent: contactID) }

    func isProcessed(_ messageID: String, from contactID: String) throws -> Bool {
        try records.contains(.processed, id: Self.join(contactID, messageID))
    }

    func markProcessed(_ messageID: String, from contactID: String, at time: Int64) throws {
        let id = Self.join(contactID, messageID)
        try put(.processed, id: id, parent: contactID, ProcessedRecord(id: id, time: time))
    }

    func processed(from contactID: String) throws -> [ProcessedRecord] { try values(.processed, parent: contactID) }

    func restore(_ record: ProcessedRecord, from contactID: String) throws {
        guard record.id.hasPrefix(contactID + "|") else { throw BackupFailure.damaged }
        try put(.processed, id: record.id, parent: contactID, record)
    }

    func pruneProcessed(now: Int64) throws {
        try records.transaction {
            try pruneAppliedFrames(before: now - Self.processedRetention)
            for contact in try contacts() {
                let known: [ProcessedRecord] = try values(.processed, parent: contact.id)
                for record in known where record.time < now - Self.processedRetention {
                    try records.delete(.processed, id: record.id)
                }
            }
        }
    }

    func removeContact(_ id: String, forgetting: Bool = false) throws {
        try records.transaction {
            if forgetting { try setForgotten(id, true) }
            for kind in [RecordKind.message, .outgoing, .processed, .parcel] { try records.deleteAll(kind, parent: id) }
            for session in try vanishSessions(with: id) { try records.delete(.vanishing, id: Self.join(id, session.id)) }
            try records.delete(.session, id: id)
            try records.delete(.contact, id: id)
            try setNote(NoteKey.farewell(id), nil)
            try clearChatData(of: id)
        }
    }

    static func join(_ contactID: String, _ messageID: String) -> String { contactID + "|" + messageID }

    func value<Value: Decodable>(_ kind: RecordKind, id: String) throws -> Value? {
        try records.get(kind, id: id).map { try JSONDecoder().decode(Value.self, from: $0) }
    }

    func values<Value: Decodable>(_ kind: RecordKind, parent: String = "", newest limit: Int? = nil) throws -> [Value] {
        let decoder = JSONDecoder()
        return try records.list(kind, parent: parent, newest: limit).map { try decoder.decode(Value.self, from: $0) }
    }

    func put(_ kind: RecordKind, id: String, parent: String = "", _ value: some Encodable) throws {
        try records.put(kind, id: id, parent: parent, JSONEncoder().encode(value))
    }
}

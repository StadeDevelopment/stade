import Foundation
import StadeCrypto
import StadeStorage

public enum StoreFailure: Error, Equatable, Sendable {
    case damaged
    case wrongKey
}

enum RecordKind: Int64, CaseIterable, Sendable {
    case check = 0
    case identity = 1
    case settings = 2
    case contact = 3
    case session = 4
    case message = 5
    case outgoing = 6
    case processed = 7
    case vanishing = 8
    case onion = 9
    case note = 10
    case parcel = 11
    case group = 12
    case groupMember = 13
    case groupRemoval = 14
    case groupMessage = 15
    case appliedFrame = 16
    case stadium = 17
    case stadiumMember = 18
    case stadiumMessage = 19
    case sticker = 30
    case stickerPack = 31
    case chat = 32
    case scheduled = 33
    case star = 34
    case profile = 35
    case linkPreview = 36
    case wallpaper = 37
    case avatar = 38
}

final class RecordStore {
    static let fileName = "stade.records"
    private static let label = "stade.ios.record.v1"
    private static let checkValue = Data("STADE-IOS-RECORDS-1".utf8)
    private static let nonceLength = 12

    struct Version: Hashable {
        let tag: Data
        let nonce: Data
    }

    private let database: SQLiteDatabase
    private let recordKey: SecretBytes
    private let indexKey: SecretBytes

    init(file: URL, dataKey: SecretBytes, creating: Bool) throws {
        guard creating || FileManager.default.fileExists(atPath: file.path) else { throw StoreFailure.damaged }
        var derived = try dataKey.withData {
            try CoreCrypto.hkdfSHA256(secret: $0, salt: Data(), info: Data("stade.ios.store.v1".utf8), length: 64)
        }
        defer { derived.erase() }
        recordKey = SecretBytes(copying: derived.slice(0, 32))
        indexKey = SecretBytes(copying: derived.slice(32, 32))
        database = try SQLiteDatabase(path: file.path)
        try database.executeScript("PRAGMA journal_mode=DELETE; PRAGMA secure_delete=ON; PRAGMA synchronous=FULL;")
        if creating {
            try database.executeScript("""
            CREATE TABLE record(sequence INTEGER PRIMARY KEY AUTOINCREMENT, kind INTEGER NOT NULL, tag BLOB NOT NULL, \
            parent BLOB NOT NULL, payload BLOB NOT NULL, UNIQUE(kind, tag));
            CREATE INDEX record_parent ON record(kind, parent, sequence);
            """)
            try put(.check, id: "check", Self.checkValue)
        } else {
            guard try get(.check, id: "check") == Self.checkValue else { throw StoreFailure.wrongKey }
        }
    }

    func erase() {
        recordKey.erase()
        indexKey.erase()
        try? database.close()
    }

    func put(_ kind: RecordKind, id: String, parent: String = "", _ value: Data) throws {
        let tag = try self.tag(kind, id)
        let group = try self.tag(kind, "parent\0" + parent)
        let nonce = try CoreCrypto.randomBytes(Self.nonceLength)
        let sealed = try recordKey.withData {
            try CoreCrypto.sealChaCha20Poly1305(
                key: $0, nonce: nonce, plaintext: value, associatedData: associatedData(kind, tag, group)
            )
        }
        try database.execute(
            """
            INSERT INTO record(kind, tag, parent, payload) VALUES(?, ?, ?, ?) \
            ON CONFLICT(kind, tag) DO UPDATE SET parent = excluded.parent, payload = excluded.payload
            """,
            [.integer(kind.rawValue), .blob(tag), .blob(group), .blob(nonce + sealed)]
        )
    }

    func get(_ kind: RecordKind, id: String) throws -> Data? { try get(kind, tag: tag(kind, id)) }

    func versions(_ kind: RecordKind, parent: String, newest limit: Int? = nil) throws -> [Version] {
        let rows = try database.query(
            "SELECT tag, substr(payload, 1, ?) FROM record WHERE kind = ? AND parent = ? ORDER BY sequence DESC LIMIT ?",
            [
                .integer(Int64(Self.nonceLength)), .integer(kind.rawValue), .blob(tag(kind, "parent\0" + parent)),
                .integer(Int64(limit ?? -1))
            ]
        ) { Version(tag: $0.blob(0), nonce: $0.blob(1)) }
        return rows.reversed()
    }

    func get(_ kind: RecordKind, tag: Data) throws -> Data? {
        try database.query(
            "SELECT parent, payload FROM record WHERE kind = ? AND tag = ?", [.integer(kind.rawValue), .blob(tag)]
        ) { try open(kind, tag: tag, parent: $0.blob(0), payload: $0.blob(1)) }.first
    }

    func contains(_ kind: RecordKind, id: String) throws -> Bool { try get(kind, id: id) != nil }

    func list(_ kind: RecordKind, parent: String = "", newest limit: Int? = nil) throws -> [Data] {
        let rows = try database.query(
            "SELECT tag, parent, payload FROM record WHERE kind = ? AND parent = ? ORDER BY sequence DESC LIMIT ?",
            [.integer(kind.rawValue), .blob(tag(kind, "parent\0" + parent)), .integer(Int64(limit ?? -1))]
        ) { try open(kind, tag: $0.blob(0), parent: $0.blob(1), payload: $0.blob(2)) }
        return rows.reversed()
    }

    func next(_ kind: RecordKind, parent: String, after sequence: Int64) throws -> (sequence: Int64, contents: Data)? {
        try database.query(
            """
            SELECT sequence, tag, parent, payload FROM record \
            WHERE kind = ? AND parent = ? AND sequence > ? ORDER BY sequence LIMIT 1
            """,
            [.integer(kind.rawValue), .blob(tag(kind, "parent\0" + parent)), .integer(sequence)]
        ) { ($0.integer(0), try open(kind, tag: $0.blob(1), parent: $0.blob(2), payload: $0.blob(3))) }.first
    }

    func delete(_ kind: RecordKind, id: String) throws {
        try database.execute("DELETE FROM record WHERE kind = ? AND tag = ?", [.integer(kind.rawValue), .blob(tag(kind, id))])
    }

    func deleteAll(_ kind: RecordKind, parent: String) throws {
        try database.execute(
            "DELETE FROM record WHERE kind = ? AND parent = ?",
            [.integer(kind.rawValue), .blob(tag(kind, "parent\0" + parent))]
        )
    }

    func transaction<Value>(_ body: () throws -> Value) throws -> Value { try database.transaction(body) }

    private func tag(_ kind: RecordKind, _ id: String) throws -> Data {
        try indexKey.withData { try CoreCrypto.hmacSHA256(key: $0, input: kind.rawValue.bigEndianData + Data(id.utf8)) }
    }

    private func associatedData(_ kind: RecordKind, _ tag: Data, _ parent: Data) -> Data {
        .concatenating(Data(Self.label.utf8), kind.rawValue.bigEndianData, tag, parent)
    }

    private func open(_ kind: RecordKind, tag: Data, parent: Data, payload: Data) throws -> Data {
        guard payload.count > Self.nonceLength else { throw StoreFailure.damaged }
        let opened = try recordKey.withData {
            CoreCrypto.openChaCha20Poly1305(
                key: $0, nonce: payload.slice(0, Self.nonceLength), ciphertext: payload.from(Self.nonceLength),
                associatedData: associatedData(kind, tag, parent)
            )
        }
        guard let opened else { throw kind == .check ? StoreFailure.wrongKey : StoreFailure.damaged }
        return opened
    }
}

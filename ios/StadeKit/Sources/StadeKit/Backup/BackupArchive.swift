import Foundation
import StadeCrypto

public enum BackupFailure: Error, Equatable, Sendable {
    case weakPassphrase
    case notABackup
    case otherPlatform
    case newerVersion
    case wrongPassphrase
    case damaged
}

public enum BackupFile {
    public static let fileExtension = "stadeios"
    public static let minimumPassphraseLength = 8
    static let production = Argon2Parameters(memoryKib: 65_536, iterations: 3, parallelism: 1)

    public static func accepts(passphrase: String) -> Bool { passphrase.count >= minimumPassphraseLength }

    public static func check(_ file: URL, passphrase: String) throws {
        try BackupReader(file, passphrase: passphrase).close()
    }

    public static func verify(_ file: URL, passphrase: String) throws -> BackupContents {
        let reader = try BackupReader(file, passphrase: passphrase)
        defer { reader.close() }
        var bytes: Int64 = 0, kinds = Set<RecordKind>()
        while let item = try reader.item() {
            bytes += Int64(item.contents.count)
            kinds.insert(item.kind)
        }
        guard kinds.contains(.identity) else { throw BackupFailure.damaged }
        return BackupContents(bytes: bytes, hasOnionAddress: kinds.contains(.onion))
    }
}

public struct BackupContents: Equatable, Sendable {
    public let bytes: Int64
    public let hasOnionAddress: Bool

    public var size: String {
        switch bytes {
        case (1 << 30)...: "\(bytes >> 30) GB"
        case (1 << 20)...: "\(bytes >> 20) MB"
        case (1 << 10)...: "\(bytes >> 10) KB"
        default: "\(bytes) B"
        }
    }
}

struct BackupItem {
    static let maximumLength = 16 * WireRecord.maximumPayload

    let kind: RecordKind
    let contents: Data
}

struct BackupHeader {
    static let length = 45
    private static let family = Data("STDBI".utf8)
    private static let otherFamily = Data("STDBK".utf8)
    private static let version = UInt8(ascii: "1")
    private static let saltLength = 16
    private static let prefixLength = 8

    let encoded: Data

    init(parameters: Argon2Parameters) throws {
        var output = Self.family + [Self.version]
        for value in [parameters.memoryKib, parameters.iterations, parameters.parallelism] {
            output += UInt32(value).bigEndianData
        }
        output += try CoreCrypto.randomBytes(Self.saltLength + Self.prefixLength)
        output += UInt32(BackupWriter.chunkLength).bigEndianData.suffix(3)
        encoded = output
    }

    init(_ contents: Data) throws {
        let family = contents.prefix(Self.family.count)
        guard family != Self.otherFamily else { throw BackupFailure.otherPlatform }
        guard family == Self.family, contents.count > Self.family.count else { throw BackupFailure.notABackup }
        guard contents.slice(Self.family.count, 1).first == Self.version else { throw BackupFailure.newerVersion }
        guard contents.count == Self.length else { throw BackupFailure.damaged }
        encoded = contents
        guard (8...262_144).contains(field(0)), (1...10).contains(field(1)), (1...4).contains(field(2)),
              contents.suffix(3) == UInt32(BackupWriter.chunkLength).bigEndianData.suffix(3)
        else { throw BackupFailure.damaged }
    }

    private func field(_ index: Int) -> Int {
        encoded.slice(6 + index * 4, 4).reduce(0) { $0 << 8 | Int($1) }
    }

    func key(for passphrase: String) throws -> SecretBytes {
        var characters = Data(passphrase.precomposedStringWithCompatibilityMapping.utf8)
        defer { characters.erase() }
        return try CoreCrypto.argon2id(
            password: characters, salt: encoded.slice(18, Self.saltLength),
            parameters: Argon2Parameters(memoryKib: field(0), iterations: field(1), parallelism: field(2))
        )
    }

    func nonce(_ index: UInt32) -> Data { encoded.slice(34, Self.prefixLength) + index.bigEndianData }

    func associatedData(_ index: UInt32, isLast: Bool) -> Data { encoded + index.bigEndianData + [isLast ? 1 : 0] }
}

final class BackupWriter {
    static let chunkLength = 256 * 1024
    static let tagLength = 16

    private let handle: FileHandle
    private let header: BackupHeader
    private let key: SecretBytes
    private var pending = Data()
    private var index: UInt32 = 0

    init(_ file: URL, passphrase: String, parameters: Argon2Parameters) throws {
        header = try BackupHeader(parameters: parameters)
        key = try header.key(for: passphrase)
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtection)
        #endif
        try header.encoded.write(to: file, options: options)
        handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
    }

    func append(_ item: BackupItem) throws {
        guard item.contents.count <= BackupItem.maximumLength else { throw BackupFailure.damaged }
        pending += [UInt8(item.kind.rawValue)]
        pending += UInt32(item.contents.count).bigEndianData
        pending += item.contents
        var start = 0
        while pending.count - start > Self.chunkLength {
            try write(pending.slice(start, Self.chunkLength), isLast: false)
            start += Self.chunkLength
        }
        if start > 0 { pending = pending.from(start) }
    }

    func finish() throws {
        try write(pending, isLast: true)
        try handle.synchronize()
        close()
    }

    func close() {
        pending.erase()
        key.erase()
        try? handle.close()
    }

    private func write(_ chunk: Data, isLast: Bool) throws {
        let sealed = try key.withData {
            try CoreCrypto.sealChaCha20Poly1305(
                key: $0, nonce: header.nonce(index), plaintext: chunk, associatedData: header.associatedData(index, isLast: isLast)
            )
        }
        try handle.write(contentsOf: sealed)
        index += 1
    }
}

final class BackupReader {
    private let handle: FileHandle
    private let header: BackupHeader
    private let key: SecretBytes
    private var buffer = Data()
    private var index: UInt32 = 0
    private var next: Data
    private var isFinished = false

    init(_ file: URL, passphrase: String) throws {
        guard let handle = try? FileHandle(forReadingFrom: file) else { throw BackupFailure.notABackup }
        self.handle = handle
        header = try BackupHeader(try handle.read(upToCount: BackupHeader.length) ?? Data())
        next = try Self.chunk(from: handle)
        guard next.count >= BackupWriter.tagLength else { throw BackupFailure.damaged }
        key = try header.key(for: passphrase)
        do {
            try advance()
        } catch BackupFailure.damaged {
            throw BackupFailure.wrongPassphrase
        }
    }

    func item() throws -> BackupItem? {
        guard try fill(1) else { return nil }
        guard try fill(5), let kind = RecordKind(rawValue: Int64(buffer.slice(0, 1).first ?? 0)) else { throw BackupFailure.damaged }
        let length = buffer.slice(1, 4).reduce(0) { $0 << 8 | Int($1) }
        guard length <= BackupItem.maximumLength, try fill(5 + length) else { throw BackupFailure.damaged }
        defer { buffer = buffer.from(5 + length) }
        return BackupItem(kind: kind, contents: buffer.slice(5, length))
    }

    func close() {
        buffer.erase()
        key.erase()
        try? handle.close()
    }

    private func fill(_ count: Int) throws -> Bool {
        while buffer.count < count {
            guard !isFinished else { return false }
            try advance()
        }
        return true
    }

    private func advance() throws {
        let sealed = next
        guard sealed.count >= BackupWriter.tagLength else { throw BackupFailure.damaged }
        next = try Self.chunk(from: handle)
        let opened = try key.withData {
            CoreCrypto.openChaCha20Poly1305(
                key: $0, nonce: header.nonce(index), ciphertext: sealed,
                associatedData: header.associatedData(index, isLast: next.isEmpty)
            )
        }
        guard let opened else { throw BackupFailure.damaged }
        buffer += opened
        index += 1
        isFinished = next.isEmpty
    }

    private static func chunk(from handle: FileHandle) throws -> Data {
        try handle.read(upToCount: BackupWriter.chunkLength + BackupWriter.tagLength) ?? Data()
    }
}

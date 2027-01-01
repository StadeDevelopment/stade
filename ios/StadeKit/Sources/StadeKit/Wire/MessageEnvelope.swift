import Foundation
import StadeCrypto

public struct MessageEnvelope: Equatable, Sendable {
    public let messageID: String
    public let timestamp: Int64
    public let ratchetFrame: Data

    private static let binaryVersion: UInt8 = 1

    public init(messageID: String, timestamp: Int64, ratchetFrame: Data) {
        self.messageID = messageID
        self.timestamp = timestamp
        self.ratchetFrame = ratchetFrame
    }

    public init?(json: Data) {
        struct Fields: Decodable {
            let messageId: String
            let timestamp: Int64
            let ratchetFrame: Data
        }
        guard let fields = KotlinJSON.decode(Fields.self, from: json) else { return nil }
        self.init(messageID: fields.messageId, timestamp: fields.timestamp, ratchetFrame: fields.ratchetFrame)
    }

    public init?(binary: Data) {
        var reader = ByteReader(binary)
        guard binary.count >= 10, reader.take(1) == Data([Self.binaryVersion]),
              let length = reader.unsignedInteger(length: 1), length > 0,
              let identifier = reader.take(length), let time = reader.take(8), let frame = reader.take(reader.remaining)
        else { return nil }
        self.init(
            messageID: identifier.lossyText,
            timestamp: Int64(bitPattern: time.unsignedInteger(at: 0, length: 8)),
            ratchetFrame: frame
        )
    }

    public init?(record: WireRecord) {
        switch record.type {
        case .message: self.init(json: record.payload)
        case .binaryMessage: self.init(binary: record.payload)
        default: return nil
        }
    }

    public var json: Data {
        var output = KotlinJSON()
        output.add("messageId", messageID)
        output.add("timestamp", timestamp)
        output.add("ratchetFrame", base64: ratchetFrame)
        return output.data
    }

    public var binary: Data? {
        let identifier = Data(messageID.utf8)
        guard let length = UInt8(exactly: identifier.count) else { return nil }
        return .concatenating(Data([Self.binaryVersion, length]), identifier, timestamp.bigEndianData, ratchetFrame)
    }

    public func record(wireProtocol: Int) -> WireRecord {
        guard wireProtocol >= Hello.currentWireProtocol, let binary else { return WireRecord(type: .message, payload: json) }
        return WireRecord(type: .binaryMessage, payload: binary)
    }

    public static func associatedData(_ first: Data, _ second: Data, messageID: String, timestamp: Int64) throws -> Data {
        let ordered = second.precedes(first) ? second + first : first + second
        return try CoreCrypto.blake2b256(.concatenating(
            Data("stade-ad-v2".utf8), ordered, Data(messageID.utf8), timestamp.bigEndianData
        ))
    }
}

public struct Acknowledgement: Equatable, Sendable {
    public let messageID: String

    public init(messageID: String) { self.messageID = messageID }

    public init?(json: Data) {
        struct Fields: Decodable { let messageId: String }
        guard let fields = KotlinJSON.decode(Fields.self, from: json) else { return nil }
        messageID = fields.messageId
    }

    public var json: Data {
        var output = KotlinJSON()
        output.add("messageId", messageID)
        return output.data
    }
}

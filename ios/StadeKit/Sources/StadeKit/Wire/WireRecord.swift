import Foundation

public enum RecordType: UInt8, CaseIterable, Sendable {
    case hello = 1
    case auth = 2
    case message = 3
    case acknowledgement = 4
    case ping = 5
    case bye = 6
    case kemOffer = 7
    case binaryMessage = 8
}

public struct WireRecord: Equatable, Sendable {
    public static let maximumPayload = 4 * 1024 * 1024
    static let maximumFrame = headerLength + maximumPayload
    private static let headerLength = 5

    public let type: RecordType
    public let payload: Data

    public init(type: RecordType, payload: Data) {
        self.type = type
        self.payload = payload
    }

    public init?(frame: Data) {
        guard frame.count >= Self.headerLength, let type = RecordType(rawValue: frame[frame.startIndex]) else { return nil }
        let length = Int(frame.unsignedInteger(at: 1, length: 4))
        guard length <= Self.maximumPayload, frame.count >= Self.headerLength + length else { return nil }
        self.type = type
        payload = frame.slice(Self.headerLength, length)
    }

    public func encoded() throws -> Data {
        guard payload.count <= Self.maximumPayload else { throw ProtocolFailure.tooLarge }
        return .concatenating(Data([type.rawValue]), UInt32(payload.count).bigEndianData, payload)
    }
}

public enum ProtocolFailure: Error, Equatable, Sendable {
    case tooLarge
    case closed
    case timedOut
    case unexpectedRecord
    case versionMismatch(peerIsNewer: Bool)
    case malformedIdentity
    case connectedToSelf
    case identityMismatch
    case transcriptMismatch
    case signatureRejected
    case notAdmitted
    case sessionUnavailable
}

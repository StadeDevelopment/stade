import Foundation

public enum Attachment {
    public static let maximumBytes = 1800 * 1024
    static let maximumEncodedLength = (maximumBytes + 2) / 3 * 4
    static let videoPrefix = "STADE_VID_V1:"
    static let stickerPrefix = "STADE_STK_V1:"
    static let voicePrefix = "STADE_VOI_V1:"

    static func decode(_ encoded: some Collection<UInt8>, limit: Int = maximumEncodedLength) -> Data? {
        guard encoded.count <= limit else { return nil }
        let characters = Data(encoded)
        guard let decoded = Data(base64Encoded: characters), decoded.base64EncodedData() == characters else { return nil }
        return decoded
    }

    static func video(_ contents: Data, caption: String) -> String {
        videoPrefix + contents.base64EncodedString() + (caption.isEmpty ? "" : "\n" + caption)
    }

    static func sticker(_ contents: Data) -> String { stickerPrefix + contents.base64EncodedString() }
}

public struct VoiceNote: Equatable, Sendable {
    public let stream: Data
    public let duration: Int

    init(stream: Data, duration: Int) {
        self.stream = stream
        self.duration = duration
    }

    public init(recording samples: [Int16]) throws {
        guard samples.count >= OpusVoice.minimumSamples else { throw VoiceFailure.tooShort }
        let kept = Array(samples.prefix(OpusVoice.maximumSamples))
        stream = try OpusVoice.encode(kept)
        duration = kept.count * 1000 / OpusVoice.sampleRate
    }

    var body: String { Attachment.voicePrefix + (UInt32(bitPattern: Int32(clamping: duration)).bigEndianData + stream).base64EncodedString() }

    public func samples() throws -> [Int16] { try OpusVoice.decode(stream) }
}

extension MessageBody {
    private var payload: Substring.UTF8View { content[...].utf8.drop { $0 != 0x3a }.dropFirst() }

    public var attachment: Data? {
        switch kind {
        case .image, .video: Attachment.decode(payload.prefix { $0 != 0x0a })
        case .sticker: Attachment.decode(payload)
        default: nil
        }
    }

    public var voice: VoiceNote? {
        guard kind == .voice, let contents = Attachment.decode(payload, limit: WireRecord.maximumPayload), contents.count >= 4 else { return nil }
        return VoiceNote(stream: contents.from(4), duration: Int(Int32(truncatingIfNeeded: contents.unsignedInteger(at: 0, length: 4))))
    }
}

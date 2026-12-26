import Foundation

extension StadeSession {
    static let waitingLimit = WireRecord.maximumPayload / 4 * 3 - 16 * 1024

    public func send(_ voice: VoiceNote, to contactID: String, replyingTo target: String? = nil) async throws {
        guard voice.duration >= 1000, !voice.stream.isEmpty else { throw VoiceFailure.tooShort }
        try await deliver(voice.body, to: contactID, replyingTo: target)
    }

    public func send(_ video: MessageVideo, caption: String = "", to contactID: String, replyingTo target: String? = nil) async throws {
        try await deliver(video.body(caption: KotlinText.trimmed(caption)), to: contactID, replyingTo: target)
    }

    public func send(_ sticker: Sticker, to contactID: String, replyingTo target: String? = nil) async throws {
        try await deliver(Attachment.sticker(sticker.contents), to: contactID, replyingTo: target)
    }
}

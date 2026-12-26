import Foundation
import StadeKit

enum ChatRoom: Hashable {
    case contact(String)
    case group(String)
    case stadium(String)

    var id: String {
        switch self {
        case .contact(let id), .group(let id), .stadium(let id): id
        }
    }

    var scope: StarScope {
        switch self {
        case .contact: .direct
        case .group: .group
        case .stadium: .stadium
        }
    }

    var isContact: Bool { scope == .direct }
}

enum ChatPart: Sendable {
    case text(String)
    case picture(MessageImage, caption: String)
    case video(MessageVideo, caption: String)
    case voice(VoiceNote)
    case sticker(Sticker)

    func content() throws -> OutgoingContent? {
        switch self {
        case .text: nil
        case .picture(let picture, let caption): .image(picture, caption: caption)
        case .video(let video, let caption): try .video(video.data, caption: caption)
        case .voice(let note): try .voice(opus: note.stream, milliseconds: note.duration)
        case .sticker(let sticker): try .sticker(sticker.contents)
        }
    }
}

extension StadeSession {
    func send(_ part: ChatPart, to room: ChatRoom, replyingTo reply: String? = nil) async throws {
        switch room {
        case .contact(let id):
            switch part {
            case .text(let text): try await send(text, to: id, replyingTo: reply)
            case .picture(let picture, let caption): try await send(picture, caption: caption, to: id, replyingTo: reply)
            case .video(let video, let caption): try await send(video, caption: caption, to: id, replyingTo: reply)
            case .voice(let note): try await send(note, to: id, replyingTo: reply)
            case .sticker(let sticker): try await send(sticker, to: id, replyingTo: reply)
            }
        case .group(let id):
            if case .text(let text) = part { return try await send(text, toGroup: id, replyingTo: reply) }
            if let content = try part.content() { try await send(content, toGroup: id, replyingTo: reply) }
        case .stadium(let id):
            if case .text(let text) = part { return try await post(text, toStadium: id) }
            if let content = try part.content() { try await post(content, toStadium: id) }
        }
    }

    func delete(_ messages: Set<String>, in room: ChatRoom) async throws {
        switch room {
        case .contact(let id): try deleteMessages(messages, in: id)
        case .group(let id): try deleteGroupMessages(Array(messages), inGroup: id)
        case .stadium(let id): for message in messages { try await deleteStadiumMessage(message, inStadium: id) }
        }
    }
}

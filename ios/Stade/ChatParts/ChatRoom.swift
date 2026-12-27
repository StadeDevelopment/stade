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

    func content() throws -> OutgoingContent {
        switch self {
        case .text(let text): try .text(text)
        case .picture(let picture, let caption): .image(picture, caption: caption)
        case .video(let video, let caption): try .video(video.data, caption: caption)
        case .voice(let note): try .voice(opus: note.stream, milliseconds: note.duration)
        case .sticker(let sticker): try .sticker(sticker.contents)
        }
    }
}

extension StadeSession {
    func send(_ parts: [ChatPart], to room: ChatRoom, replyingTo reply: String? = nil, clearingDraft: Bool = false) throws {
        let contents = try parts.map { try $0.content() }
        switch room {
        case .contact(let id): try send(contents, to: id, replyingTo: reply, clearingDraft: clearingDraft)
        case .group(let id): try send(contents, toGroup: id, replyingTo: reply, clearingDraft: clearingDraft)
        case .stadium(let id): try post(contents, toStadium: id, clearingDraft: clearingDraft)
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

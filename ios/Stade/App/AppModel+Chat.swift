import Foundation
import StadeKit

struct ChatDetails: Sendable {
    var attributes = [String: ChatAttributes]()
    var profile = ChatPreferences()
}

extension StadeSession {
    func chatDetails() throws -> ChatDetails { ChatDetails(attributes: try chatAttributes(), profile: try preferences()) }
}

enum HomeChat: Hashable, Identifiable, ListedChat {
    case contact(ChatSummary)
    case room(RoomSummary)

    var id: String {
        switch self {
        case .contact(let chat): chat.id
        case .room(let room): room.id
        }
    }

    var name: String {
        switch self {
        case .contact(let chat): chat.nickname
        case .room(let room): room.name
        }
    }

    var unread: Int {
        switch self {
        case .contact(let chat): chat.unread
        case .room(let room): room.unread
        }
    }

    var lastActivity: Int64 {
        switch self {
        case .contact(let chat): chat.lastActivity
        case .room(let room): room.lastActivity
        }
    }

    var isMuted: Bool {
        switch self {
        case .contact(let chat): chat.isMuted
        case .room(let room): room.isMuted
        }
    }

    var route: Route {
        switch self {
        case .contact(let chat): .chat(chat.id)
        case .room(let room): room.route
        }
    }
}

enum HomeRemoval {
    case contacts
    case groups
    case stadiums

    init?(_ chats: [HomeChat]) {
        func holds(_ matches: (HomeChat) -> Bool) -> Bool { !chats.isEmpty && chats.allSatisfy(matches) }
        if holds({ if case .contact = $0 { true } else { false } }) {
            self = .contacts
        } else if holds({ if case .room(.group) = $0 { true } else { false } }) {
            self = .groups
        } else if holds({ if case .room(.stadium(let stadium)) = $0 { !stadium.isOwner } else { false } }) {
            self = .stadiums
        } else {
            return nil
        }
    }
}

extension AppModel {
    var chats: [HomeChat] {
        ChatOrder.sorted(snapshot.chats.map(HomeChat.contact) + snapshot.rooms.map(HomeChat.room), by: attributes)
    }

    var archivedUnread: Int { ChatOrder.archivedUnread(chats, by: attributes) }
    var archivedCount: Int { chats.count { isArchived($0.id) } }

    func isArchived(_ chatID: String) -> Bool { attributes[chatID]?.isArchived == true }

    func listed(archived: Bool, matching query: String = "") -> [HomeChat] {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard wanted.isEmpty else {
            return chats.filter { (!archived || isArchived($0.id)) && ChatOrder.matches($0.name, wanted) }
        }
        return chats.filter { isArchived($0.id) == archived }
    }

    func presence(of chat: ChatSummary) -> ProfileStatus {
        let known = attributes[chat.id]
        return .presence(status: known?.status ?? "", isConnected: chat.isConnected, everConnected: known?.everConnected == true)
    }

    func archive(_ chats: [HomeChat], _ isArchived: Bool) async {
        let ids = chats.map(\.id)
        await perform { session in for id in ids { try await session.setArchived(isArchived, chat: id) } }
    }

    func pin(_ chat: HomeChat, _ isPinned: Bool) async {
        let id = chat.id
        await perform { try await $0.setPinned(isPinned, chat: id) }
    }

    func mute(_ chats: [HomeChat], _ isMuted: Bool) async {
        await perform { session in
            for chat in chats {
                switch chat {
                case .contact(let contact): try await session.setMuted(contact: contact.id, isMuted)
                case .room(.group(let group)): try await session.setMuted(group: group.id, isMuted)
                case .room(.stadium(let stadium)): try await session.setMuted(stadium: stadium.id, isMuted)
                }
            }
        }
    }

    func remove(_ chats: [HomeChat]) async {
        for chat in chats {
            switch chat {
            case .contact(let contact): await remove(contact.id)
            case .room(let room): _ = await leave(room)
            }
        }
    }

    func searchMessages(_ query: String) async -> [MessageMatch] { await perform { try await $0.searchEverywhere(query) } ?? [] }

    func open(_ match: MessageMatch) {
        switch match.scope {
        case .direct: show(.chat(match.chatID, message: match.message.id))
        case .group: show(.group(match.chatID, message: match.message.id))
        case .stadium: show(.stadium(match.chatID, message: match.message.id))
        }
    }

    func setProfile(status: ProfileStatus, bio: String) async { await perform { try await $0.setProfile(status: status, bio: bio) } }
    func setAvatar(_ contents: Data?) async { await perform { try await $0.setAvatar(picture: contents) } }

    func tools(for room: ChatRoom) -> ConversationTools {
        let tools = ConversationTools(room: room, access: self, strings: ChatStrings(language), player: VoicePlayer()) { [weak self] in
            self?.reason(for: $0) ?? ""
        }
        composers.add(tools)
        return tools
    }

    func reason(for failure: any Error) -> String {
        switch failure as? MessageFailure {
        case .tooLong: strings(.messageTooLong)
        case .reserved: strings(.messageReserved)
        default: strings(.operationFailed)
        }
    }
}

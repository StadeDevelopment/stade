import Foundation
import StadeKit

extension AppModel {
    private static let joinLimit = Duration.seconds(5 * 60)

    func room<Value: Sendable>(
        _ operation: @Sendable (StadeSession) async throws -> Value
    ) async -> Result<Value, RoomFailure>? {
        await perform { session in
            do {
                return .success(try await operation(session))
            } catch let failure as RoomFailure {
                return .failure(failure)
            }
        }
    }

    func group(_ id: String) -> GroupSummary? { snapshot.groups.first { $0.id == id } }
    func stadium(_ id: String) -> StadiumSummary? { snapshot.stadiums.first { $0.id == id } }

    func contactPictures() async -> [String: Data] {
        await perform { try await $0.chatAttributes().compactMapValues(\.avatar) } ?? [:]
    }

    func picture(of member: GroupMember, in pictures: [String: Data]) -> Data? {
        member.isSelf ? profile.avatar : pictures[member.id]
    }

    func summary(of room: RoomSummary, _ attributes: ChatAttributes) -> String {
        var parts = [room.name]
        if attributes.pinnedAt != nil { parts.append(strings(.pinChatAction)) }
        if room.isMuted { parts.append(strings(.muteChatAction)) }
        if room.unread > 0 { parts.append(strings.plural(.unread, room.unread)) }
        parts.append(line(of: room))
        return parts.joined(separator: ", ")
    }

    func line(of room: RoomSummary) -> String {
        switch room {
        case .group(let group):
            guard let preview = group.preview else { return strings(.noMessages) }
            let text = strings.preview(preview)
            return group.previewSender.map { "\($0): \(text)" } ?? text
        case .stadium(let stadium): return strings(.stadiumSubscriberCount, stadium.subscriberCount)
        }
    }

    var panelRoute: Route? { path.last ?? (tab == .radar ? .radar : nil) }

    func openCard(_ creation: HomeCreation?) { if isUnlocked { card = creation } }

    func showPendingInvitation() {
        guard pendingInvitation != nil, card != .contact else { return }
        card = nil
        create(.contact)
    }

    func waitForStadium(_ join: PendingJoin) async -> Bool {
        let deadline = ContinuousClock.now + Self.joinLimit
        while ContinuousClock.now < deadline, isUnlocked {
            if stadium(join.id) != nil { return true }
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return false }
        }
        if isUnlocked { await perform { try await $0.cancelJoin(join) } }
        return false
    }

    func close(room id: String) {
        guard let first = path.firstIndex(where: { $0.conversation == id }) else { return }
        path.removeSubrange(first...)
    }

    func leave(_ room: RoomSummary) async -> Bool {
        let left = await perform { session in
            switch room {
            case .group(let group): try await session.leaveGroup(group.id)
            case .stadium(let stadium): try await session.leaveStadium(stadium.id)
            }
        } != nil
        if left { close(room: room.id) }
        return left
    }

    func deleteStadium(_ id: String) async {
        if await perform({ try await $0.deleteStadium(id) }) != nil { close(room: id) }
    }

    func reconnect(to contactID: String) async { await retryConnection(contactID) }

    func setMuted(_ room: RoomSummary, _ isMuted: Bool) async {
        await perform { session in
            switch room {
            case .group(let group): try await session.setMuted(group: group.id, isMuted)
            case .stadium(let stadium): try await session.setMuted(stadium: stadium.id, isMuted)
            }
        }
    }
}

enum RoomSummary: Hashable, Identifiable, Sendable {
    case group(GroupSummary)
    case stadium(StadiumSummary)

    var id: String {
        switch self {
        case .group(let group): group.id
        case .stadium(let stadium): stadium.id
        }
    }

    var name: String {
        switch self {
        case .group(let group): group.name
        case .stadium(let stadium): stadium.name
        }
    }

    var isMuted: Bool {
        switch self {
        case .group(let group): group.isMuted
        case .stadium(let stadium): stadium.isMuted
        }
    }

    var lastActivity: Int64 {
        switch self {
        case .group(let group): group.lastActivity
        case .stadium(let stadium): stadium.lastActivity
        }
    }

    var unread: Int { if case .group(let group) = self { group.unread } else { 0 } }

    var route: Route {
        switch self {
        case .group(let group): .group(group.id)
        case .stadium(let stadium): .stadium(stadium.id)
        }
    }
}

extension SessionSnapshot {
    var rooms: [RoomSummary] { groups.map(RoomSummary.group) + stadiums.map(RoomSummary.stadium) }
}

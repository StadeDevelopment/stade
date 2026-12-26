import StadeKit
import StadeUI
import SwiftUI

struct AvatarCheck: View {
    @Environment(\.stadePalette) private var palette

    var body: some View {
        Icon(.check, size: 26)
            .foregroundStyle(palette.onPrimary.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.primary.color.opacity(0.72), in: Circle())
            .accessibilityHidden(true)
    }
}

struct HomeSelectionBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @State private var confirms = false
    let chats: [HomeChat]
    let onClear: () -> Void

    private var isMuted: Bool { chats.allSatisfy(\.isMuted) }
    private var isArchived: Bool { chats.allSatisfy { model.isArchived($0.id) } }

    var body: some View {
        let removal = HomeRemoval(chats)
        HStack(spacing: 0) {
            button(.close, .cancelSelection, "cancelSelection", onClear)
            Text(strings(.selectedCount, chats.count)).typography(.titleMedium).frame(maxWidth: .infinity, alignment: .leading)
            button(isMuted ? .volumeUp : .volumeOff, isMuted ? .unmuteChatAction : .muteChatAction, "muteChats") {
                let mutes = !isMuted
                run { await model.mute(chats, mutes) }
            }
            button(isArchived ? .unarchive : .archive, isArchived ? .unarchiveChatAction : .archiveChatAction, "archiveChats") {
                let archives = !isArchived
                run { await model.archive(chats, archives) }
            }
            if let removal {
                button(removal == .contacts ? .delete : .logout, removal == .contacts ? .deleteContact : .leaveAction, "removeChats") {
                    confirms = true
                }
                .foregroundStyle(palette.error.color)
            }
        }
        .foregroundStyle(palette.onBackground.color)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(palette.surfaceContainerHigh.color)
        .confirmation(
            strings(removal?.title ?? .deleteSelectedContactsTitle), message: strings(removal?.message ?? .deleteSelectedContactsBody, chats.count),
            icon: removal == .contacts ? .delete : .logout, isPresented: $confirms,
            confirm: strings(removal == .contacts ? .delete : .leaveAction), cancel: strings(.cancel)
        ) {
            Task { [chats] in
                await model.remove(chats)
                onClear()
            }
        }
    }

    private func run(_ action: @escaping () async -> Void) {
        Task { await action() }
        onClear()
    }

    private func button(_ icon: StadeIcon, _ title: AppText, _ identifier: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Icon(icon, size: 24).frame(width: 48, height: 48).contentShape(Rectangle()) }
            .buttonStyle(StadePressStyle())
            .accessibilityLabel(strings(title))
            .accessibilityIdentifier(identifier)
    }
}

extension HomeRemoval {
    var title: AppText {
        switch self {
        case .contacts: .deleteSelectedContactsTitle
        case .groups: .leaveSelectedGroupsTitle
        case .stadiums: .leaveSelectedStadiumsTitle
        }
    }

    var message: AppText {
        switch self {
        case .contacts: .deleteSelectedContactsBody
        case .groups: .leaveSelectedGroupsBody
        case .stadiums: .leaveSelectedStadiumsBody
        }
    }
}

struct MessageMatches: View {
    private static let limit = 30

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @State private var matches = [MessageMatch]()
    @State private var searched = ""
    let query: String
    let hasChats: Bool
    var isPanel = false

    private var wanted: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !wanted.isEmpty {
                if !matches.isEmpty {
                    Text(strings(.searchResultsSectionMessages))
                        .typography(.labelLarge)
                        .foregroundStyle(palette.onSurfaceVariant.color)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(matches) { row($0) }
                } else if !hasChats, searched == wanted {
                    Text(strings(.noSearchResults))
                        .typography(isPanel ? .bodySmall : .bodyMedium)
                        .foregroundStyle(palette.onSurfaceVariant.color)
                        .frame(maxWidth: .infinity)
                        .padding(isPanel ? 24 : 32)
                        .accessibilityIdentifier("noSearchResults")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: wanted) {
            guard !wanted.isEmpty else { return matches = [] }
            guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
            let found = await model.searchMessages(wanted)
            guard !Task.isCancelled else { return }
            matches = Array(found.prefix(Self.limit))
            searched = wanted
        }
    }

    private func row(_ match: MessageMatch) -> some View {
        Button { model.open(match) } label: {
            HStack(spacing: 8) {
                avatar(match).padding(.trailing, isPanel ? 4 : 8)
                VStack(alignment: .leading, spacing: 0) {
                    Text(match.nickname).typography(.titleSmall, weight: .semibold)
                    Text(match.message.content.content).typography(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color.opacity(0.8))
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(model.time(of: match.message.timestamp)).typography(.labelSmall).foregroundStyle(palette.onSurfaceVariant.color.opacity(0.8))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("messageMatch")
    }

    private func avatar(_ match: MessageMatch) -> some View {
        let icon: StadeIcon? = switch match.scope {
        case .direct: nil
        case .group: .group
        case .stadium: .podcasts
        }
        return Avatar(name: match.nickname, key: Data(), size: isPanel ? 36 : 40, icon: icon)
    }
}

struct ArchiveNotice: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings

    var body: some View {
        Button { model.open(.archiveSettings) } label: {
            Text(strings(model.profile.unarchivesOnMessage ? .archiveNoticeUnarchiveBanner : .archiveNoticeBanner))
                .typography(.labelMedium)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityIdentifier("archiveNotice")
    }
}

struct ChatMarks: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let chat: ChatSummary

    var body: some View {
        if chat.isVerified { VerifiedMark(size: 16) }
        if model.attributes[chat.id]?.pinnedAt != nil { mark(.pushPin) }
        if chat.isMuted { mark(.volumeOff) }
    }

    private func mark(_ icon: StadeIcon) -> some View {
        Icon(icon, size: 14).foregroundStyle(palette.onSurfaceVariant.color)
    }
}

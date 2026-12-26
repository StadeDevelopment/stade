import StadeKit
import StadeUI
import SwiftUI

struct RoomRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    let room: RoomSummary
    var attributes = ChatAttributes()
    var isSelected = false
    var isPanel = false
    let onOpen: () -> Void
    var onHold: (() -> Void)?
    var onAvatar: (() -> Void)?

    var body: some View {
        HStack(spacing: isPanel ? 12 : 16) {
            HStack(spacing: 8) {
                if isPanel { Capsule().fill(isSelected ? palette.primary.color : .clear).frame(width: 3, height: 36) }
                Avatar(room: room, size: isPanel ? 44 : 52)
                    .overlay { if isSelected, !isPanel { AvatarCheck() } }
                    .onTapGesture { if let onAvatar { onAvatar() } else { onOpen() } }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(room.name).typography(isPanel ? .bodyLarge : .titleMedium, weight: .semibold)
                    if attributes.pinnedAt != nil { mark(.pushPin) }
                    if room.isMuted { mark(.volumeOff) }
                }
                HStack(spacing: 6) {
                    Text(line).typography(.bodySmall).frame(maxWidth: .infinity, alignment: .leading)
                    if isPanel, case .group(let group) = room, group.preview != nil {
                        Text(model.time(of: group.lastActivity)).typography(.labelSmall).layoutPriority(1)
                    }
                }
                .foregroundStyle(palette.onSurfaceVariant.color.opacity(isPanel ? 1 : 0.8))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if room.unread > 0 { badge }
        }
        .padding(isPanel ? 10 : 16)
        .background(background, in: RoundedRectangle(cornerRadius: isPanel ? 14 : 0))
        .contentShape(Rectangle())
        .modifier(RoomHold(action: onHold))
        .onTapGesture(perform: onOpen)
        .modifier(RoomMenu(room: room, attributes: attributes, isEnabled: isPanel))
        .padding(.horizontal, isPanel ? 8 : 0)
        .padding(.vertical, isPanel ? 2 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, onOpen)
        .accessibilityIdentifier("room")
    }

    private var background: Color {
        guard isSelected else { return .clear }
        return isPanel ? palette.surfaceContainerHigh.color : palette.primary.color.opacity(0.1)
    }

    private var line: String {
        switch room {
        case .group(let group):
            guard let preview = group.preview else { return strings(.noMessages) }
            let text = model.strings.preview(preview)
            return group.previewSender.map { "\($0): \(text)" } ?? text
        case .stadium(let stadium): return strings(.stadiumSubscriberCount, stadium.subscriberCount)
        }
    }

    private var summary: String {
        var parts = [room.name]
        if room.isMuted { parts.append(strings(.muteChatAction)) }
        if room.unread > 0 { parts.append(model.strings.plural(.unread, room.unread)) }
        parts.append(line)
        return parts.joined(separator: ", ")
    }

    private func mark(_ icon: StadeIcon) -> some View {
        Icon(icon, size: 14).foregroundStyle(palette.onSurfaceVariant.color)
    }

    private var badge: some View {
        Text(room.unread > 99 ? "99+" : "\(room.unread)")
            .typography(.labelSmall, weight: .bold)
            .foregroundStyle(palette.onPrimary.color)
            .padding(.horizontal, 5)
            .frame(minWidth: isPanel ? 22 : 24, minHeight: isPanel ? 22 : 24)
            .background(isPanel ? palette.primary.color : palette.onSurfaceVariant.color, in: Capsule())
    }
}

private struct RoomHold: ViewModifier {
    let action: (() -> Void)?

    func body(content: Content) -> some View {
        if let action { content.onLongPressGesture(perform: action) } else { content }
    }
}

private struct RoomAction: Identifiable {
    let id: String
    let icon: StadeIcon
    let title: AppText
    let run: () async -> Void

    @MainActor static func all(for room: RoomSummary, _ attributes: ChatAttributes, _ model: AppModel) -> [RoomAction] {
        let archives = !attributes.isArchived, pins = attributes.pinnedAt == nil, mutes = !room.isMuted
        var actions = [
            RoomAction(id: "archiveRoom", icon: archives ? .archive : .unarchive, title: archives ? .archiveChatAction : .unarchiveChatAction) {
                await model.perform { try await $0.setArchived(archives, chat: room.id) }
            },
            RoomAction(id: "pinRoom", icon: .pushPin, title: pins ? .pinChatAction : .unpinChatAction) {
                await model.perform { try await $0.setPinned(pins, chat: room.id) }
            },
            RoomAction(id: "muteRoom", icon: mutes ? .volumeOff : .volumeUp, title: mutes ? .muteChatAction : .unmuteChatAction) {
                await model.setMuted(room, mutes)
            }
        ]
        if case .stadium(let stadium) = room {
            actions.append(RoomAction(id: "stadiumInfo", icon: .info, title: .stadiumInfoTitle) { model.open(.stadiumInfo(stadium.id)) })
        }
        return actions
    }
}

private struct RoomMenu: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.appStrings) private var strings
    let room: RoomSummary
    let attributes: ChatAttributes
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content.contextMenu {
                ForEach(RoomAction.all(for: room, attributes, model)) { action in
                    Button { Task { await action.run() } } label: {
                        Label { Text(strings(action.title)) } icon: { Icon(action.icon, size: 18) }
                    }
                }
            }
        } else { content }
    }
}

struct RoomActions: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.appStrings) private var strings
    @Binding var selected: RoomSummary?
    @State private var attributes = ChatAttributes()
    @State private var leaving: RoomSummary?
    @State private var confirms = false

    func body(content: Content) -> some View {
        content
            .sensoryFeedback(.impact, trigger: selected) { _, room in room != nil }
            .dialog(isPresented: Binding { selected != nil } set: { if !$0 { selected = nil } }) {
                if let room = selected { card(room) }
            }
            .onChange(of: leaving) { _, room in confirms = room != nil }
            .confirmation(
                strings(isStadium ? .leaveStadiumConfirmTitle : .leaveGroupTitle),
                message: strings(isStadium ? .leaveStadiumConfirmBody : .leaveGroupBody), icon: .logout,
                isPresented: $confirms, confirm: strings(.leaveAction), cancel: strings(.cancel)
            ) { if let room = leaving { Task { _ = await model.leave(room) } } }
            .onChange(of: confirms) { _, shown in if !shown { leaving = nil } }
    }

    private var isStadium: Bool { if case .stadium = leaving { true } else { false } }

    private func card(_ room: RoomSummary) -> some View {
        DialogCard {
            Avatar(room: room, size: 56)
            Text(room.name).typography(.titleLarge).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            VStack(spacing: 12) {
                ForEach(RoomAction.all(for: room, attributes, model)) { action in
                    Button {
                        selected = nil
                        Task { await action.run() }
                    } label: { label(action.icon, action.title) }
                        .buttonStyle(.action(.tonal, fills: true))
                        .accessibilityIdentifier(action.id)
                }
                if canLeave(room) {
                    Button {
                        selected = nil
                        Task {
                            try? await Task.sleep(for: .seconds(0.35))
                            leaving = room
                        }
                    } label: { label(.logout, leaveTitle(room)) }
                        .buttonStyle(.action(.destructiveOutline, fills: true))
                        .accessibilityIdentifier("leaveRoom")
                }
            }
        }
        .task(id: room.id) { attributes = await model.perform { try await $0.chatAttributes() }?[room.id] ?? ChatAttributes() }
    }

    private func canLeave(_ room: RoomSummary) -> Bool {
        if case .stadium(let stadium) = room { !stadium.isOwner } else { true }
    }

    private func leaveTitle(_ room: RoomSummary) -> AppText {
        if case .stadium = room { .leaveStadiumAction } else { .leaveGroupAction }
    }

    private func label(_ icon: StadeIcon, _ title: AppText) -> some View {
        Label { Text(strings(title)) } icon: { Icon(icon, size: 20) }
    }
}

extension View {
    func roomActions(_ selected: Binding<RoomSummary?>) -> some View { modifier(RoomActions(selected: selected)) }
    func officialStadiumQuestion() -> some View { modifier(OfficialStadiumQuestion()) }
}

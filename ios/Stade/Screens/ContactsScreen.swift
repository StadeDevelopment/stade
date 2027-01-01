import StadeKit
import StadeUI
import SwiftUI

struct ContactsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searching = false
    @State private var query = ""
    @State private var held: ChatSummary?
    @State private var heldRoom: RoomSummary?
    @State private var deleting: ChatSummary?
    @State private var chosen = Set<String>()
    @FocusState private var searchFocused: Bool
    var isArchive = false

    private var isEmpty: Bool { model.snapshot.chats.isEmpty && model.snapshot.rooms.isEmpty }

    var body: some View {
        let chats = model.listed(archived: isArchive, matching: query)
        let picked = chats.filter { chosen.contains($0.id) }
        VStack(spacing: 0) {
            Group { if isArchive { archiveBar } else { topBar } }.zIndex(1)
            if !picked.isEmpty {
                HomeSelectionBar(chats: picked) { choose([]) }.transition(.move(edge: .top).combined(with: .opacity))
            }
            ScrollView {
                VStack(spacing: 0) {
                    LazyVStack(spacing: 0) {
                        if !isArchive { TorCard() }
                        VersionBanner()
                        if isArchive {
                            ArchiveNotice()
                            if chats.isEmpty { note(.noArchivedChats).multilineTextAlignment(.center).padding(32) }
                        } else if query.allSatisfy(\.isWhitespace) {
                            StadeyRow()
                        }
                        ForEach(chats) { row($0, chooses: !picked.isEmpty) }
                    }
                    MessageMatches(query: query, hasChats: !chats.isEmpty)
                }
                .homeBarClearance(!isArchive)
            }
            .scrollDismissesKeyboard(.interactively)
            .overlay { if isEmpty, !isArchive { empty } }
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .contactActions(selected: $held, deleting: $deleting)
        .roomActions($heldRoom)
        .onChange(of: isEmpty) { _, isEmpty in if isEmpty { closeSearch() } }
    }

    @ViewBuilder private func row(_ chat: HomeChat, chooses: Bool) -> some View {
        let isChosen = chosen.contains(chat.id), toggle = { choose(chosen.symmetricDifference([chat.id])) }
        let open = { if chooses { toggle() } else { model.open(chat.route) } }
        switch chat {
        case .contact(let contact):
            ContactRow(chat: contact, isSelected: isChosen, onOpen: open, onHold: { held = contact }, onAvatar: toggle)
        case .room(let room):
            RoomRow(
                room: room, attributes: model.attributes[room.id] ?? ChatAttributes(), isSelected: isChosen, onOpen: open,
                onHold: { heldRoom = room }, onAvatar: toggle
            )
        }
    }

    private func choose(_ chats: Set<String>) { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { chosen = chats } }

    private var archiveBar: some View {
        TopBar(tone: palette.surfaceContainerHighest, onBack: { model.back() }) {
            BarTitle(text: strings(.archivedChatsTitle))
        } actions: {
            Menu {
                Button(strings(.archiveSettingsTitle)) { model.open(.archiveSettings) }.accessibilityIdentifier("archiveSettings")
            } label: { Icon(.moreVert, size: 24).frame(width: 48, height: 48).contentShape(Rectangle()) }
                .accessibilityLabel(strings(.archiveSettingsTitle))
                .accessibilityIdentifier("archiveMenu")
        }
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            if searching { searchField } else {
                IdentityHeader()
                Spacer(minLength: 8)
                if !isEmpty {
                    PillButton(icon: .search, label: model.strings(.search), identifier: "search") {
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.2)) { searching = true }
                        searchFocused = true
                    }
                }
                PillButton(icon: .archive, label: strings(.archivedChatsTitle), identifier: "openArchive", badge: model.archivedUnread) {
                    model.open(.archive)
                }
                SettingsGear(isPill: true)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 22)
        .frame(minHeight: 64)
        .background(palette.surfaceContainerHighest.color, ignoresSafeAreaEdges: .top)
    }

    private var searchField: some View {
        HStack(spacing: 0) {
            TextField(model.strings(.search), text: $query)
                .typography(.bodyLarge)
                .focused($searchFocused)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .padding(.leading, 18)
                .frame(minHeight: 44)
                .accessibilityIdentifier("searchField")
            Button { withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.2)) { closeSearch() } } label: {
                Icon(.close, size: 20).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(StadePressStyle())
            .accessibilityLabel(model.strings(.closeSearch))
            .accessibilityIdentifier("closeSearch")
        }
        .foregroundStyle(palette.onBackground.color)
        .background(palette.surfaceContainerHigh.color, in: Capsule())
        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
        .transition(.scale(scale: 0.4, anchor: .trailing).combined(with: .opacity))
    }

    private func closeSearch() {
        searching = false
        query = ""
        searchFocused = false
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Text(model.strings(.noChatsTitle)).typography(.titleMedium).accessibilityIdentifier("noContacts")
            note(.noContactsHint)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .homeBarClearance()
    }

    private func note(_ key: AppText) -> some View {
        Text(strings(key)).typography(.bodyMedium).foregroundStyle(palette.onSurfaceVariant.color)
    }
}

private struct ContactRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let chat: ChatSummary
    let isSelected: Bool
    let onOpen: () -> Void
    let onHold: () -> Void
    let onAvatar: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            Avatar(name: chat.nickname, key: chat.signingKey, size: 52, picture: model.attributes[chat.id]?.avatar)
                .overlay { if isSelected { AvatarCheck() } }
                .overlay(alignment: .bottomTrailing) { ProfileStatusDot(status: model.presence(of: chat), size: 14) }
                .onTapGesture(perform: onAvatar)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(chat.nickname).typography(.titleMedium)
                    ChatMarks(chat: chat)
                }
                ChatPreviewText(chat: chat, opacity: 0.8)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if chat.unread > 0 {
                Text("\(chat.unread)")
                    .typography(.labelSmall, weight: .bold)
                    .foregroundStyle(palette.onPrimary.color)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 24, minHeight: 24)
                    .background(palette.onSurfaceVariant.color, in: Capsule())
            }
        }
        .padding(16)
        .background(isSelected ? palette.primary.color.opacity(0.1) : .clear)
        .contactRow(chat, model: model, isSelected: isSelected, onOpen: onOpen, onHold: onHold, onChoose: onAvatar)
    }
}

struct ChatPreviewText: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    let chat: ChatSummary
    var opacity = 1.0

    var body: some View {
        let isTyping = model.attributes[chat.id]?.isTyping == true
        Text(isTyping ? strings(.typingIndicator) : model.preview(of: chat))
            .typography(.bodySmall)
            .foregroundStyle(isTyping ? palette.primary.color : palette.onSurfaceVariant.color.opacity(opacity))
    }
}

extension AppModel {
    func preview(of chat: ChatSummary) -> String { chat.preview.map(strings.preview) ?? strings(.conversationEmpty) }

    func summary(of chat: ChatSummary) -> String {
        var parts = [chat.nickname]
        if chat.isVerified { parts.append(strings(.verified)) }
        let presence = presence(of: chat)
        if presence != .none { parts.append(ChatStrings(language)(presence.title)) }
        if attributes[chat.id]?.isTyping == true { parts.append(ChatStrings(language)(.typingIndicator)) }
        if chat.unread > 0 { parts.append(strings.plural(.unread, chat.unread)) }
        parts.append(preview(of: chat))
        return parts.joined(separator: ", ")
    }
}

extension View {
    func contactRow(
        _ chat: ChatSummary, model: AppModel, isSelected: Bool, onOpen: @escaping () -> Void, onHold: (() -> Void)? = nil,
        onChoose: (() -> Void)? = nil
    ) -> some View {
        contentShape(Rectangle())
            .modifier(HoldGesture(action: onHold))
            .onTapGesture(perform: onOpen)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.summary(of: chat))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, onOpen)
            .accessibilityActions {
                Button(model.strings(.viewProfile)) { model.open(.profile(chat.id)) }
                if let onChoose { Button(model.strings(.selected, 1), action: onChoose) }
            }
            .accessibilityIdentifier("chat")
    }

    func contactActions(selected: Binding<ChatSummary?>, deleting: Binding<ChatSummary?>) -> some View {
        modifier(ContactActions(selected: selected, deleting: deleting))
    }
}

struct ContactAction: Identifiable {
    let id: String
    let icon: StadeIcon
    let title: AppText
    let run: () async -> Void

    @MainActor static func all(for chat: ChatSummary, _ model: AppModel) -> [ContactAction] {
        let archives = !model.isArchived(chat.id), pins = model.attributes[chat.id]?.pinnedAt == nil, mutes = !chat.isMuted
        let entry = HomeChat.contact(chat)
        return [
            ContactAction(id: "archiveChat", icon: archives ? .archive : .unarchive, title: archives ? .archiveChatAction : .unarchiveChatAction) {
                await model.archive([entry], archives)
            },
            ContactAction(id: "pinChat", icon: .pushPin, title: pins ? .pinChatAction : .unpinChatAction) { await model.pin(entry, pins) },
            ContactAction(id: "muteChat", icon: mutes ? .volumeOff : .volumeUp, title: mutes ? .muteChatAction : .unmuteChatAction) {
                await model.mute([entry], mutes)
            }
        ]
    }
}

private struct HoldGesture: ViewModifier {
    let action: (() -> Void)?

    func body(content: Content) -> some View {
        if let action { content.onLongPressGesture(perform: action) } else { content }
    }
}

private struct ContactActions: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var selected: ChatSummary?
    @Binding var deleting: ChatSummary?
    @Environment(\.appStrings) private var strings
    @State private var confirms = false

    func body(content: Content) -> some View {
        content
            .sensoryFeedback(.impact, trigger: selected) { _, chat in chat != nil }
            .dialog(isPresented: Binding { selected != nil } set: { if !$0 { selected = nil } }) {
                if let chat = selected { card(chat) }
            }
            .onChange(of: deleting) { _, chat in confirms = chat != nil }
            .confirmation(
                model.strings(.deleteContactTitle, deleting?.nickname ?? ""), message: model.strings(.deleteContactBody), icon: .delete,
                isPresented: $confirms, confirm: model.strings(.delete), cancel: model.strings(.cancel)
            ) {
                guard let chat = deleting else { return }
                Task { await model.remove(chat.id) }
            }
            .onChange(of: confirms) { _, shown in if !shown { deleting = nil } }
    }

    private func card(_ chat: ChatSummary) -> some View {
        DialogCard {
            Avatar(name: chat.nickname, key: chat.signingKey, size: 56, picture: model.attributes[chat.id]?.avatar)
            Text(chat.nickname).typography(.titleLarge).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            VStack(spacing: 12) {
                ForEach(ContactAction.all(for: chat, model)) { action in
                    Button {
                        selected = nil
                        Task { await action.run() }
                    } label: { Label { Text(strings(action.title)) } icon: { Icon(action.icon, size: 20) } }
                        .buttonStyle(.action(.tonal, fills: true))
                        .accessibilityIdentifier(action.id)
                }
                Button {
                    selected = nil
                    model.open(.profile(chat.id))
                } label: { Label { Text(model.strings(.viewProfile)) } icon: { Icon(.person, size: 18) } }
                    .buttonStyle(.action(.tonal, fills: true))
                    .accessibilityIdentifier("viewProfile")
                Button {
                    selected = nil
                    Task {
                        try? await Task.sleep(for: .seconds(0.35))
                        deleting = chat
                    }
                } label: { Label { Text(model.strings(.deleteContact)) } icon: { Icon(.delete, size: 18) } }
                    .buttonStyle(.action(.destructiveOutline, fills: true))
                    .accessibilityIdentifier("deleteChat")
            }
        }
    }
}

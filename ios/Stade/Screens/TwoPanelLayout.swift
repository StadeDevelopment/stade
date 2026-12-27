import StadeKit
import StadeUI
import SwiftUI

struct TwoPanelLayout: View {
    private static let listWidth: CGFloat = 320

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var creation: HomeCreation?

    var body: some View {
        HStack(spacing: 0) {
            ContactPanel { creation = $0 }.frame(width: Self.listWidth)
            Rectangle().fill(palette.outlineVariant.color).frame(width: 1).ignoresSafeArea()
            detail
                .id(content)
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .mask { Rectangle().ignoresSafeArea() }
        }
        .animation(.easeInOut(duration: reduceMotion ? 0.2 : 0.3), value: content)
        .dialog(isPresented: Binding { creation != nil } set: { if !$0 { creation = nil } }) {
            ModalCard(close: { creation = nil }) { CreationScreen(creation: creation ?? .contact, isEmbedded: true) }
        }
        .onChange(of: model.path) { creation = nil }
        .onChange(of: model.pendingInvitation, initial: true) { openInvitation() }
        .onChange(of: creation) { openInvitation() }
    }

    private func openInvitation() {
        guard model.pendingInvitation != nil, creation == nil else { return }
        model.path = []
        model.create(.contact)
    }

    private enum Detail: Hashable {
        case empty
        case add(HomeCreation)
        case route(Route)
    }

    private var content: Detail {
        if let route = model.path.last { return .route(route) }
        return model.tab == .add ? .add(model.creation) : .empty
    }

    @ViewBuilder private var detail: some View {
        switch content {
        case .empty: EmptyPanel()
        case .add(let creation): CreationScreen(creation: creation, isEmbedded: true)
        case .route(let route): RouteScreen(route: route, isPanel: true)
        }
    }
}

private struct EmptyPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            BrandMark(size: 125).padding(.bottom, 16)
            Text("Stade").typography(.titleLarge)
            Text(model.strings(.selectContactHint)).typography(.bodyMedium).multilineTextAlignment(.center).padding(.top, 4)
        }
        .foregroundStyle(palette.onSurfaceVariant.color)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.surfaceContainerLow.color, ignoresSafeAreaEdges: .all)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("emptyPanel")
    }
}

private struct ModalCard<Content: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let close: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        content
            .overlay(alignment: .topTrailing) {
                Button(action: close) { Icon(.close, size: 24).frame(width: 48, height: 48).contentShape(Rectangle()) }
                    .buttonStyle(StadePressStyle())
                    .foregroundStyle(palette.onSurfaceVariant.color)
                    .padding(8)
                    .accessibilityLabel(model.strings(.close))
                    .accessibilityIdentifier("closeModal")
            }
            .frame(maxWidth: 560, maxHeight: 620)
            .background(palette.surface.color)
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .padding(24)
            .foregroundStyle(palette.onBackground.color)
            .tint(palette.primary.color)
    }
}

private struct ContactPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @State private var query = ""
    @State private var showsArchive = false
    @State private var deleting: ChatSummary?
    let onCreate: (HomeCreation) -> Void

    private var isEmpty: Bool { model.snapshot.chats.isEmpty && model.snapshot.rooms.isEmpty }
    private var isSearching: Bool { !query.allSatisfy(\.isWhitespace) }

    var body: some View {
        let chats = model.listed(archived: showsArchive, matching: query)
        VStack(spacing: 0) {
            header
            if !isEmpty { searchField }
            TorCard().padding(.horizontal, -8)
            ScrollView {
                LazyVStack(spacing: 0) {
                    VersionBanner()
                    if !showsArchive, !isSearching { PanelStadeyRow() }
                    if showsArchive, !isSearching {
                        ArchiveNotice()
                        if chats.isEmpty {
                            Text(strings(.noArchivedChats))
                                .typography(.bodyMedium)
                                .foregroundStyle(palette.onSurfaceVariant.color)
                                .multilineTextAlignment(.center)
                                .padding(24)
                        }
                    }
                    ForEach(chats) { row($0) }
                    MessageMatches(query: query, hasChats: !chats.isEmpty, isPanel: true)
                }
                .padding(.bottom, 78)
            }
            .scrollDismissesKeyboard(.interactively)
            .overlay { if isEmpty, !showsArchive { empty } }
        }
        .overlay(alignment: .bottom) { UserBar(onCreate: onCreate).ignoresSafeArea(.keyboard) }
        .background(palette.surfaceContainerLow.color, ignoresSafeAreaEdges: .all)
        .contactActions(selected: .constant(nil), deleting: $deleting)
    }

    private var header: some View {
        HStack(spacing: 0) {
            if showsArchive {
                Button { showsArchive = false } label: { Icon(.arrowBack, size: 24).frame(width: 48, height: 48).contentShape(Rectangle()) }
                    .buttonStyle(StadePressStyle())
                    .accessibilityLabel(strings(.back))
                    .accessibilityIdentifier("closeArchive")
            }
            Text(showsArchive ? strings(.archivedChatsTitle) : "Stade")
                .typography(.titleMedium)
                .lineLimit(1)
                .padding(.leading, showsArchive ? 4 : 16)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if !showsArchive {
                Button { showsArchive = true } label: {
                    Icon(.archive, size: 24)
                        .foregroundStyle(palette.onSurfaceVariant.color)
                        .frame(width: 48, height: 48)
                        .overlay(alignment: .bottomLeading) { CountBadge(count: model.archivedUnread).offset(x: 3, y: -3) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(StadePressStyle())
                .accessibilityLabel(strings(.archivedChatsTitle))
                .accessibilityIdentifier("openArchive")
            }
        }
        .padding(.trailing, 4)
        .frame(minHeight: 64)
    }

    @ViewBuilder private func row(_ chat: HomeChat) -> some View {
        let isSelected = model.path.contains { $0.conversation == chat.id }
        switch chat {
        case .contact(let contact):
            PanelRow(chat: contact, isSelected: isSelected) { model.show(chat.route) }.contextMenu { menu(contact) }
        case .room(let room):
            RoomRow(room: room, attributes: model.attributes[room.id] ?? ChatAttributes(), isSelected: isSelected, isPanel: true) {
                model.show(chat.route)
            }
        }
    }

    @ViewBuilder private func menu(_ chat: ChatSummary) -> some View {
        ForEach(ContactAction.all(for: chat, model)) { action in
            Button { Task { await action.run() } } label: { Label { Text(strings(action.title)) } icon: { Icon(action.icon, size: 18) } }
        }
        Divider()
        Button {
            model.show(.chat(chat.id))
            model.open(.profile(chat.id))
        } label: {
            Label { Text(strings(.viewProfileAction)) } icon: { Icon(.person, size: 18) }
        }
        Divider()
        Button(role: .destructive) { deleting = chat } label: {
            Label { Text(strings(.deleteContact)) } icon: { Icon(.delete, size: 18) }
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Icon(.search, size: 20).foregroundStyle(palette.onSurfaceVariant.color).accessibilityHidden(true)
            TextField(model.strings(.search), text: $query)
                .typography(.bodyMedium)
                .autocorrectionDisabled()
                .frame(minHeight: 48)
                .accessibilityIdentifier("searchField")
            if !query.isEmpty {
                Button { query = "" } label: { Icon(.close, size: 18).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(StadePressStyle())
                    .accessibilityLabel(model.strings(.closeSearch))
            }
        }
        .padding(.leading, 14)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Icon(.personAdd, size: 52).foregroundStyle(palette.onSurfaceVariant.color).accessibilityHidden(true)
            Text(model.strings(.noChatsTitle)).typography(.titleMedium).accessibilityIdentifier("noContacts")
            Text(model.strings(.noChatsBody)).typography(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color)
            Button {
                model.create(.contact)
            } label: { Label { Text(model.strings(.addContact)) } icon: { Icon(.personAdd, size: 18) } }
                .buttonStyle(.action(.tonal))
                .padding(.top, 4)
                .accessibilityIdentifier("addFirstContact")
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .padding(.bottom, 78)
    }
}

private struct PanelRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let chat: ChatSummary
    let isSelected: Bool
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Capsule().fill(isSelected ? palette.primary.color : .clear).frame(width: 3, height: 36).padding(.trailing, 8)
            Avatar(name: chat.nickname, key: chat.signingKey, size: 42, picture: model.attributes[chat.id]?.avatar)
                .overlay(alignment: .bottomTrailing) {
                    ProfileStatusDot(status: model.presence(of: chat), size: 11, ring: palette.surfaceContainerLow)
                }
                .padding(.trailing, 12)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(chat.nickname).typography(.bodyLarge, weight: .semibold)
                    ChatMarks(chat: chat)
                }
                HStack(spacing: 6) {
                    ChatPreviewText(chat: chat).frame(maxWidth: .infinity, alignment: .leading)
                    if chat.preview != nil { Text(model.time(of: chat.lastActivity)).typography(.labelSmall).layoutPriority(1) }
                }
                .foregroundStyle(palette.onSurfaceVariant.color)
            }
            .lineLimit(1)
            if chat.unread > 0 {
                Text(chat.unread > 99 ? "99+" : "\(chat.unread)")
                    .typography(.labelSmall)
                    .foregroundStyle(palette.onPrimary.color)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 22, minHeight: 22)
                    .background(palette.primary.color, in: Capsule())
                    .padding(.leading, 8)
            }
        }
        .padding(10)
        .background(isSelected ? palette.surfaceContainerHigh.color : .clear, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .contactRow(chat, model: model, isSelected: isSelected, onOpen: onOpen)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
    }
}

private struct UserBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @Environment(\.showsMyProfile) private var showsMyProfile
    let onCreate: (HomeCreation) -> Void

    var body: some View {
        HStack(spacing: 0) {
            if let identity = model.snapshot.identity {
                Button { showsMyProfile?.wrappedValue = true } label: { MyAvatar(identity: identity, ring: palette.surfaceContainerHigh).frame(minWidth: 44, minHeight: 44) }
                    .buttonStyle(StadePressStyle())
                    .accessibilityLabel(strings(.profileOpenAction))
                    .accessibilityIdentifier("openProfile")
                    .padding(.trailing, 7)
                VStack(alignment: .leading, spacing: 2) {
                    Text(identity.nickname).typography(.titleMedium).lineLimit(1)
                    OnionIndicator(size: 14)
                }
            }
            Spacer(minLength: 8)
            CreateButton(size: 38, icon: 22, isSelected: false, isPlain: true, onRadar: { model.show(.radar) }, onChoose: onCreate)
            SettingsGear(isPill: false)
        }
        .padding(.leading, 5)
        .padding(.trailing, 6)
        .frame(minHeight: 54)
        .background(palette.surfaceContainerHigh.color, in: Capsule())
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

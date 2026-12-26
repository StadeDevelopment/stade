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
            ModalCard(close: { creation = nil }) { AddContactScreen(isEmbedded: true) }
        }
        .onChange(of: model.pendingInvitation, initial: true) { _, pending in
            guard pending != nil, creation == nil else { return }
            model.path = []
            model.create(.contact)
        }
    }

    private enum Detail: Hashable {
        case empty
        case add
        case route(Route)
    }

    private var content: Detail {
        if let route = model.path.last { return .route(route) }
        return model.tab == .add ? .add : .empty
    }

    @ViewBuilder private var detail: some View {
        switch content {
        case .empty: EmptyPanel()
        case .add: AddContactScreen(isEmbedded: true)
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
    @State private var query = ""
    @State private var deleting: ChatSummary?
    let onCreate: (HomeCreation) -> Void

    var body: some View {
        let chats = model.snapshot.chats.matching(query)
        VStack(spacing: 0) {
            HStack {
                Text("Stade").typography(.titleMedium).accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 64)
            if !model.snapshot.chats.isEmpty { searchField }
            TorCard().padding(.horizontal, -8)
            ScrollView {
                VStack(spacing: 0) {
                    VersionBanner()
                    if query.isEmpty { PanelStadeyRow() }
                    ForEach(chats) { chat in
                        PanelRow(chat: chat, isSelected: model.path.contains { $0.conversation == chat.id }) {
                            model.show(.chat(chat.id))
                        }
                        .contextMenu {
                            Button {
                                model.show(.chat(chat.id))
                                model.open(.profile(chat.id))
                            } label: {
                                Label { Text(model.strings(.viewProfile)) } icon: { Icon(.person, size: 18) }
                            }
                            Divider()
                            Button(role: .destructive) { deleting = chat } label: {
                                Label { Text(model.strings(.deleteContact)) } icon: { Icon(.delete, size: 18) }
                            }
                        }
                    }
                    if chats.isEmpty, !query.isEmpty {
                        Text(model.strings(.noSearchResults))
                            .typography(.bodyMedium)
                            .foregroundStyle(palette.onSurfaceVariant.color)
                            .padding(24)
                    }
                }
                .padding(.bottom, 78)
            }
            .scrollDismissesKeyboard(.interactively)
            .overlay { if model.snapshot.chats.isEmpty { empty } }
        }
        .overlay(alignment: .bottom) { UserBar(onCreate: onCreate).ignoresSafeArea(.keyboard) }
        .background(palette.surfaceContainerLow.color, ignoresSafeAreaEdges: .all)
        .contactActions(selected: .constant(nil), deleting: $deleting)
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
                model.path = []
                model.tab = .add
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
            if isSelected {
                Capsule().fill(palette.primary.color).frame(width: 3, height: 36).padding(.trailing, 8)
            }
            Avatar(name: chat.nickname, key: chat.signingKey, size: 42)
                .overlay(alignment: .bottomTrailing) {
                    PresenceDot(presence: chat.presence, size: 11, ring: palette.surfaceContainerLow.color)
                }
                .padding(.trailing, 12)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(chat.nickname).typography(.bodyLarge, weight: .semibold)
                    if chat.isVerified { VerifiedMark(size: 16) }
                }
                HStack(spacing: 6) {
                    Text(model.preview(of: chat)).typography(.bodySmall).frame(maxWidth: .infinity, alignment: .leading)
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
    let onCreate: (HomeCreation) -> Void

    var body: some View {
        HStack(spacing: 0) {
            if let identity = model.snapshot.identity {
                Avatar(name: identity.nickname, key: identity.signingKey, size: 38).padding(.trailing, 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(identity.nickname).typography(.titleMedium).lineLimit(1)
                    OnionIndicator(size: 14)
                }
            }
            Spacer(minLength: 8)
            CreateButton(size: 38, icon: 22, isSelected: false, isPlain: true, onRadar: { model.show(.radar) }, onChoose: onCreate)
            SettingsGear(isPill: false)
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(height: 54)
        .background(palette.surfaceContainerHigh.color, in: Capsule())
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

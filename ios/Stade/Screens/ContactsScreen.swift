import StadeKit
import StadeUI
import SwiftUI

struct ContactsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searching = false
    @State private var query = ""
    @State private var selected: ChatSummary?
    @State private var deleting: ChatSummary?
    @FocusState private var searchFocused: Bool

    var body: some View {
        let chats = model.snapshot.chats.matching(query)
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(spacing: 0) {
                    TorCard()
                    ForEach(chats) { chat in
                        ContactRow(chat: chat) { model.open(.chat(chat.id)) } onHold: { selected = chat }
                    }
                    if chats.isEmpty, !query.isEmpty { note(.noSearchResults).padding(32) }
                }
                .padding(.bottom, HomeActionBar.clearance)
            }
            .scrollDismissesKeyboard(.interactively)
            .overlay { if model.snapshot.chats.isEmpty { empty } }
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .contactActions(selected: $selected, deleting: $deleting)
        .onChange(of: model.snapshot.chats.isEmpty) { _, isEmpty in if isEmpty { closeSearch() } }
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            if searching { searchField } else {
                IdentityHeader()
                Spacer(minLength: 8)
                if !model.snapshot.chats.isEmpty {
                    PillButton(symbol: "magnifyingglass", label: model.strings(.search), identifier: "search") {
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.2)) { searching = true }
                        searchFocused = true
                    }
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
                Image(systemName: "xmark").icon(20).frame(width: 44, height: 44).contentShape(Rectangle())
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
            note(.noChatsBody)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .padding(.bottom, HomeActionBar.clearance)
    }

    private func note(_ key: TextKey) -> some View {
        Text(model.strings(key)).typography(.bodyMedium).foregroundStyle(palette.onSurfaceVariant.color)
    }
}

private struct ContactRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let chat: ChatSummary
    let onOpen: () -> Void
    let onHold: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            Avatar(name: chat.nickname, key: chat.signingKey, size: 52)
                .overlay(alignment: .bottomTrailing) {
                    PresenceDot(presence: chat.presence, size: 14, ring: palette.surfaceContainerHighest.color)
                }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(chat.nickname).typography(.titleMedium)
                    if chat.isVerified { VerifiedMark(size: 16) }
                }
                Text(model.preview(of: chat))
                    .typography(.bodySmall)
                    .foregroundStyle(palette.onSurfaceVariant.color.opacity(0.8))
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
        .contactRow(chat, model: model, isSelected: false, onOpen: onOpen, onHold: onHold)
    }
}

extension [ChatSummary] {
    func matching(_ query: String) -> [ChatSummary] {
        let wanted = query.trimmingCharacters(in: .whitespaces)
        return wanted.isEmpty ? self : filter { $0.nickname.localizedCaseInsensitiveContains(wanted) }
    }
}

extension AppModel {
    func preview(of chat: ChatSummary) -> String { chat.preview.map(strings.preview) ?? strings(.conversationEmpty) }

    func summary(of chat: ChatSummary) -> String {
        var parts = [chat.nickname]
        if chat.isVerified { parts.append(strings(.verified)) }
        if chat.isConnected { parts.append(strings(.online)) }
        if chat.unread > 0 { parts.append(strings.plural(.unread, chat.unread)) }
        parts.append(preview(of: chat))
        return parts.joined(separator: ", ")
    }
}

extension View {
    func contactRow(
        _ chat: ChatSummary, model: AppModel, isSelected: Bool, onOpen: @escaping () -> Void, onHold: (() -> Void)? = nil
    ) -> some View {
        contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .modifier(HoldGesture(action: onHold))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.summary(of: chat))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, onOpen)
            .accessibilityAction(named: model.strings(.viewProfile)) { model.open(.profile(chat.id)) }
            .accessibilityIdentifier("chat")
    }

    func contactActions(selected: Binding<ChatSummary?>, deleting: Binding<ChatSummary?>) -> some View {
        modifier(ContactActions(selected: selected, deleting: deleting))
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
    @State private var confirms = false

    func body(content: Content) -> some View {
        content
            .sensoryFeedback(.impact, trigger: selected) { _, chat in chat != nil }
            .dialog(isPresented: Binding { selected != nil } set: { if !$0 { selected = nil } }) {
                if let chat = selected { card(chat) }
            }
            .onChange(of: deleting) { _, chat in confirms = chat != nil }
            .confirmation(
                model.strings(.deleteContactTitle, deleting?.nickname ?? ""), message: model.strings(.deleteContactBody), symbol: "trash.fill",
                isPresented: $confirms, confirm: model.strings(.delete), cancel: model.strings(.cancel)
            ) {
                guard let chat = deleting else { return }
                Task { await model.remove(chat.id) }
            }
            .onChange(of: confirms) { _, shown in if !shown { deleting = nil } }
    }

    private func card(_ chat: ChatSummary) -> some View {
        DialogCard {
            Avatar(name: chat.nickname, key: chat.signingKey, size: 56)
            Text(chat.nickname).typography(.titleLarge).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            VStack(spacing: 8) {
                Button {
                    selected = nil
                    model.open(.profile(chat.id))
                } label: { Label(model.strings(.viewProfile), systemImage: "person.fill") }
                    .buttonStyle(.action(.tonal, fills: true))
                    .accessibilityIdentifier("viewProfile")
                Button {
                    selected = nil
                    Task {
                        try? await Task.sleep(for: .seconds(0.35))
                        deleting = chat
                    }
                } label: { Label(model.strings(.deleteContact), systemImage: "trash.fill") }
                    .buttonStyle(.action(.destructiveOutline, fills: true))
                    .accessibilityIdentifier("deleteChat")
            }
        }
    }
}

import StadeKit
import StadeUI
import SwiftUI

struct StarredMessagesList: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    @State private var selected = Set<String>()
    let messages: [StarredMessage]
    let onBack: () -> Void
    let onOpen: (StarredMessage) -> Void
    let onUnstar: ([StarredMessage]) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if selected.isEmpty {
                TopBar(strings(.starredMessagesTitle), onBack: onBack)
            } else {
                TopBar(onBack: nil) {
                    HStack(spacing: 4) {
                        ChatIconButton(icon: .close, title: strings(.cancelSelection)) { selected = [] }
                        BarTitle(text: strings(.selectedCount, selected.count))
                    }
                } actions: {
                    ChatIconButton(icon: .star, title: strings(.unstarMessageAction)) {
                        onUnstar(messages.filter { selected.contains($0.id) })
                        selected = []
                    }
                }
            }
            if messages.isEmpty {
                VStack(spacing: 12) {
                    Icon(.star, size: 40)
                    Text(strings(.noStarredMessages)).typography(.bodyMedium).multilineTextAlignment(.center)
                }
                .foregroundStyle(palette.onSurfaceVariant.color)
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView { LazyVStack(spacing: 0) { ForEach(messages) { row($0) } } }
            }
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("starredMessages")
    }

    private func icon(_ scope: StarScope) -> StadeIcon {
        switch scope {
        case .direct: .person
        case .group: .group
        case .stadium: .podcasts
        }
    }

    private func row(_ entry: StarredMessage) -> some View {
        HStack(spacing: 14) {
            Icon(icon(entry.reference.scope), size: 22).foregroundStyle(palette.onSurfaceVariant.color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.nickname).typography(.titleSmall).foregroundStyle(palette.primary.color).lineLimit(1)
                Text(ChatText.preview(of: entry.message.content, labels: strings.labels)).typography(.bodyMedium).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(ChatClock.scheduled(entry.message.timestamp)).typography(.labelMedium).foregroundStyle(palette.onSurfaceVariant.color)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(selected.contains(entry.id) ? palette.primary.color.opacity(0.14) : .clear)
        .overlay(alignment: .bottom) { Divider().opacity(0.4) }
        .contentShape(Rectangle())
        .onLongPressGesture { selected.formSymmetricDifference([entry.id]) }
        .onTapGesture { if selected.isEmpty { onOpen(entry) } else { selected.formSymmetricDifference([entry.id]) } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen(entry) }
        .accessibilityAction(named: strings(.unstarMessageAction)) { onUnstar([entry]) }
    }
}

struct ArchiveSettings: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    @State private var confirms = false
    @Binding var keepsArchived: Bool
    let archivedCount: Int
    let onBack: () -> Void
    let onUnarchiveAll: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            TopBar(strings(.archiveSettingsTitle), onBack: onBack)
            ScrollView {
                VStack(spacing: 0) {
                    HStack(spacing: 16) {
                        texts(.keepChatsArchivedTitle, .keepChatsArchivedSubtitle).frame(maxWidth: .infinity, alignment: .leading)
                        Toggle(strings(.keepChatsArchivedTitle), isOn: $keepsArchived)
                            .labelsHidden()
                            .toggleStyle(TrackToggleStyle())
                            .accessibilityIdentifier("keepsArchived")
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 18)
                    Button { confirms = true } label: {
                        texts(.unarchiveAllTitle, archivedCount == 0 ? .noArchivedChats : .unarchiveAllSubtitle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(StadePressStyle())
                    .disabled(archivedCount == 0)
                }
            }
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .dialog(isPresented: $confirms) {
            MessageDialog(icon: .unarchive, title: strings(.unarchiveAllConfirmTitle)) {
                Text(strings.plural(.unarchiveAllConfirmBody, archivedCount))
            } actions: {
                Button(strings(.cancel)) { confirms = false }.buttonStyle(.action(.text))
                Button(strings(.unarchiveChatAction)) {
                    confirms = false
                    onUnarchiveAll()
                }
                .buttonStyle(.action(.text))
            }
        }
    }

    private func texts(_ title: ChatTextKey, _ detail: ChatTextKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(strings(title)).typography(.bodyLarge)
            Text(strings(detail)).typography(.labelMedium).foregroundStyle(palette.onSurfaceVariant.color)
        }
    }
}

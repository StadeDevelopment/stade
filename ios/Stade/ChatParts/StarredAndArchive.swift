import StadeKit
import StadeUI
import SwiftUI

struct StarredMessagesList: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    @State private var selected = Set<String>()
    let messages: [StarredMessage]
    let onOpen: (StarredMessage) -> Void
    let onUnstar: ([StarredMessage]) -> Void

    var body: some View {
        Group {
            if messages.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "star").font(.system(size: 36))
                    Text(strings(.noStarredMessages)).font(StadeFont.body).multilineTextAlignment(.center)
                }
                .foregroundStyle(palette.onSurfaceVariant.color)
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView { LazyVStack(spacing: 0) { ForEach(messages) { row($0) } } }
            }
        }
        .navigationTitle(selected.isEmpty ? strings(.starredMessagesTitle) : strings(.selectedCount, selected.count))
        .toolbar {
            if !selected.isEmpty {
                ToolbarItem(placement: .cancellationAction) {
                    ChatIconButton(symbol: "xmark", title: strings(.cancelSelection)) { selected = [] }
                }
                ToolbarItem(placement: .primaryAction) {
                    ChatIconButton(symbol: "star.slash", title: strings(.unstarMessageAction)) {
                        onUnstar(messages.filter { selected.contains($0.id) })
                        selected = []
                    }
                }
            }
        }
        .accessibilityIdentifier("starredMessages")
    }

    private func row(_ entry: StarredMessage) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "person.fill").foregroundStyle(palette.onSurfaceVariant.color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.nickname).font(StadeFont.titleSmall).foregroundStyle(palette.primary.color).lineLimit(1)
                Text(ChatText.preview(of: entry.message.content, labels: strings.labels)).font(StadeFont.body).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(ChatClock.scheduled(entry.message.timestamp)).font(StadeFont.label).foregroundStyle(palette.onSurfaceVariant.color)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(selected.contains(entry.id) ? palette.primary.color.opacity(0.14) : .clear)
        .overlay(alignment: .bottom) { Divider().opacity(0.4) }
        .contentShape(Rectangle())
        .onTapGesture { if selected.isEmpty { onOpen(entry) } else { selected.formSymmetricDifference([entry.id]) } }
        .onLongPressGesture { selected.formSymmetricDifference([entry.id]) }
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
    let onUnarchiveAll: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Toggle(isOn: $keepsArchived) { texts(.keepChatsArchivedTitle, .keepChatsArchivedSubtitle) }
                    .tint(TonePair(0x000000, 0x8a8a8a).color)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 18)
                    .accessibilityIdentifier("keepsArchived")
                Button { confirms = true } label: {
                    texts(.unarchiveAllTitle, archivedCount == 0 ? .noArchivedChats : .unarchiveAllSubtitle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(archivedCount == 0)
            }
        }
        .navigationTitle(strings(.archiveSettingsTitle))
        .alert(strings(.unarchiveAllConfirmTitle), isPresented: $confirms) {
            Button(strings(.unarchiveChatAction), action: onUnarchiveAll)
            Button(strings(.cancel), role: .cancel) {}
        } message: { Text(strings.plural(.unarchiveAllConfirmBody, archivedCount)) }
    }

    private func texts(_ title: ChatKey, _ detail: ChatKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(strings(title)).font(StadeFont.body)
            Text(strings(detail)).font(StadeFont.label).foregroundStyle(palette.onSurfaceVariant.color)
        }
    }
}

import StadeKit
import StadeUI
import SwiftUI

struct ChatSearchTopBar: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    let tools: ConversationTools

    var body: some View {
        HStack(spacing: 0) {
            Button { tools.search.close() } label: {
                Icon(.arrowBack, size: 24).frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .buttonStyle(StadePressStyle())
            .accessibilityLabel(strings(.closeSearch))
            .accessibilityIdentifier("closeChatSearch")
            ChatSearchBar(state: tools.search) { await tools.find($0, $1) }
        }
        .foregroundStyle(palette.onBackground.color)
        .padding(.horizontal, 4)
        .frame(minHeight: 64)
        .background(palette.surface.color, ignoresSafeAreaEdges: .top)
    }
}

struct MessageSelectionBar: View {
    struct Choice {
        let id: String
        let content: MessageBody
        let isOutgoing: Bool
    }

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @State private var confirms = false
    let tools: ConversationTools
    let chosen: [Choice]
    var canDelete = true
    let onClear: () -> Void
    let onDeleted: () -> Void

    private var ids: Set<String> { Set(chosen.map(\.id)) }
    private var single: Choice? { chosen.count == 1 ? chosen[0] : nil }
    private var isStadium: Bool { tools.room.scope == .stadium }
    private var isStarred: Bool { ids.isSubset(of: tools.starred) }
    private var isPinned: Bool { ids.isSubset(of: tools.pinned) }

    var body: some View {
        HStack(spacing: 0) {
            button(.close, .cancelSelection, "cancelSelection", onClear)
            BarTitle(text: strings(.selectedCount, chosen.count), style: .titleMedium)
                .padding(.leading, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let copied = single.flatMap({ model.copyableText($0.content) }) {
                button(.contentCopy, .copyMessage, "copyMessage") {
                    model.copy(copied)
                    tools.show(.messageCopied, .success)
                    onClear()
                }
            }
            if let single, single.content.kind == .sticker, !single.isOutgoing {
                button(.download, .saveStickerToPackAction, "keepSticker") {
                    Task { await tools.keep(single.content) }
                    onClear()
                }
            }
            button(isStarred ? .starBorder : .star, isStarred ? .unstarMessageAction : .starMessageAction, "starMessages") {
                Task { [ids] in await tools.star(ids) }
                onClear()
            }
            button(.pushPin, isPinned ? .unpinMessageAction : .pinMessageAction, "pinMessages") {
                Task { [ids] in await tools.pin(ids) }
                onClear()
            }
            .foregroundStyle(isPinned ? palette.primary.color : palette.onBackground.color)
            if canDelete {
                button(.delete, isStadium ? .deleteMessageAction : .deleteMessagesForMe, "deleteMessages") {
                    if isStadium { delete() } else { confirms = true }
                }
                .foregroundStyle(palette.error.color)
            }
        }
        .foregroundStyle(palette.onBackground.color)
        .padding(.horizontal, 4)
        .frame(minHeight: 64)
        .background(palette.surface.color, ignoresSafeAreaEdges: .top)
        .confirmation(
            strings(.deleteMessagesForMe), message: strings(.selectedCount, chosen.count), icon: .delete,
            isPresented: $confirms, confirm: strings(.delete), cancel: strings(.cancel), action: delete
        )
    }

    private func delete() {
        Task { [ids] in
            await tools.delete(ids)
            onClear()
            onDeleted()
        }
    }

    private func button(_ icon: StadeIcon, _ title: AppText, _ identifier: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Icon(icon, size: 24).frame(width: 44, height: 48).contentShape(Rectangle()) }
            .buttonStyle(StadePressStyle())
            .accessibilityLabel(strings(title))
            .accessibilityIdentifier(identifier)
    }
}

@MainActor
@Observable
final class MessageArrivals {
    private static let showing = Duration.milliseconds(400)

    private(set) var fresh = Set<String>()
    @ObservationIgnored private var known: Set<String>?

    func note(_ ids: [String]) {
        defer { known = Set(ids).union(known ?? []) }
        guard let known else { return }
        let arrived = Set(ids).subtracting(known)
        guard !arrived.isEmpty else { return }
        fresh.formUnion(arrived)
        Task { [weak self] in
            try? await Task.sleep(for: Self.showing)
            self?.fresh.subtract(arrived)
        }
    }
}

private struct MessageEntrance: ViewModifier {
    private static let curve = Animation.timingCurve(0.18, 0.9, 0.22, 1, duration: 0.28)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasEntered: Bool
    let isOutgoing: Bool

    init(isNew: Bool, isOutgoing: Bool) {
        _hasEntered = State(initialValue: !isNew)
        self.isOutgoing = isOutgoing
    }

    func body(content: Content) -> some View {
        let isShown = hasEntered || reduceMotion
        content
            .opacity(isShown ? 1 : 0)
            .scaleEffect(isShown ? 1 : 0.9, anchor: isOutgoing ? .trailing : .leading)
            .offset(x: isShown ? 0 : isOutgoing ? 18 : -18)
            .onAppear { if !hasEntered { withAnimation(Self.curve) { hasEntered = true } } }
    }
}

extension View {
    func messageEntrance(isNew: Bool, isOutgoing: Bool) -> some View { modifier(MessageEntrance(isNew: isNew, isOutgoing: isOutgoing)) }
}

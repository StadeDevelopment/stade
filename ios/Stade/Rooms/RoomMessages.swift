import StadeKit
import StadeUI
import SwiftUI

struct RoomEntry: Identifiable, Equatable {
    let message: BubbleMessage
    let author: String
    let senderID: String

    var id: String { message.id }
}

struct RoomActionsAllowed {
    var canDelete = false
    var canReply = false
    var onReact: ((String, String) -> Void)?
}

struct RoomMessages<Bar: View, Notice: View, Empty: View>: View {
    private static var farFromEnd: CGFloat { 420 }
    private static var space: String { "room" }

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection = Set<String>()
    @State private var highlighted: String?
    @State private var isFar = false
    @State private var arrivals = MessageArrivals()
    let tools: ConversationTools
    let entries: [RoomEntry]
    let hasLoaded: Bool
    var target: String?
    let allowed: RoomActionsAllowed
    let onChanged: () -> Void
    @ViewBuilder let bar: Bar
    @ViewBuilder let notice: Notice
    @ViewBuilder let empty: Empty

    private var isStadium: Bool { tools.room.scope == .stadium }
    private var pinned: [RoomEntry] { tools.pinned.compactMap { id in entries.first { $0.id == id } } }
    private var chosen: [MessageSelectionBar.Choice] {
        entries.filter { selection.contains($0.id) }.map { .init(id: $0.id, content: $0.message.content, isOutgoing: $0.message.isOutgoing) }
    }
    private var single: RoomEntry? { selection.count == 1 ? entries.first { selection.contains($0.id) } : nil }

    var body: some View {
        VStack(spacing: 0) {
            if tools.search.isActive {
                ChatSearchTopBar(tools: tools)
            } else if selection.isEmpty {
                bar
            } else {
                MessageSelectionBar(tools: tools, chosen: chosen, canDelete: allowed.canDelete) { selection = [] } onDeleted: { onChanged() }
            }
            VStack(spacing: 0) {
                if selection.isEmpty, let first = pinned.first {
                    PinnedMessageBanner(snippet: model.strings.body(of: first.message.content), count: pinned.count) {
                        flash(first.id)
                    } onUnpin: { Task { await tools.pin([first.id]) } }
                }
                notice
                messages
            }
            .background { ChatWallpaper(picture: tools.wallpaper, tone: isStadium ? palette.background : nil) }
            .clipped()
        }
        .onChange(of: hasLoaded, initial: true) { _, loaded in if loaded { arrivals.note(entries.map(\.id)) } }
        .onChange(of: entries.map(\.id)) { _, known in
            if hasLoaded { arrivals.note(known) }
            if !selection.isSubset(of: known) { selection.formIntersection(known) }
            if let reply = tools.replyTarget, !known.contains(reply.id) { tools.replyTarget = nil }
        }
    }

    private var messages: some View {
        GeometryReader { area in
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 0) {
                        LazyVStack(spacing: isStadium ? 0 : 2) {
                            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                                row(entry, after: index > 0 ? entries[index - 1] : nil)
                            }
                        }
                        Color.clear.frame(height: 1).id("end").background {
                            GeometryReader { proxy in
                                Color.clear.preference(key: RoomEnd.self, value: proxy.frame(in: .named(Self.space)).maxY)
                            }
                        }
                    }
                    .padding(.horizontal, isStadium ? 12 : 8)
                    .padding(.vertical, 12)
                    .frame(minHeight: area.size.height, alignment: .top)
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .coordinateSpace(.named(Self.space))
                .onPreferenceChange(RoomEnd.self) { end in
                    MainActor.assumeIsolated {
                        let far = end - area.size.height > Self.farFromEnd
                        if far != isFar { withAnimation(.easeOut(duration: 0.15)) { isFar = far } }
                    }
                }
                .overlay { if hasLoaded, entries.isEmpty { empty.allowsHitTesting(false) } }
                .overlay(alignment: .bottomTrailing) { if isFar { scrollButton(scroll) } }
                .overlayPreferenceValue(RoomSelection.self) { anchor in
                    if let anchor, let single, allowed.onReact != nil { reactions(for: single, near: anchor) }
                }
                .onChange(of: entries.last?.id) { _, _ in
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { scroll.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: hasLoaded, initial: true) { _, loaded in if loaded, let target { flash(target) } }
                .onChange(of: tools.search.current) { _, current in
                    if let current { withAnimation { scroll.scrollTo(current, anchor: .center) } }
                }
                .onChange(of: highlighted) { _, id in if let id { withAnimation { scroll.scrollTo(id, anchor: .center) } } }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("messageList")
    }

    private func row(_ entry: RoomEntry, after previous: RoomEntry?) -> some View {
        let message = entry.message, isReadable = message.content.kind != .unsupported
        return MessageBubble(
            message: message, author: entry.author, quote: quote(for: entry),
            isTight: !isStadium && (previous.map {
                $0.senderID == entry.senderID && $0.message.isOutgoing == message.isOutgoing && ChatText.isClose(message.timestamp, after: $0.message.timestamp)
            } ?? false),
            isSelected: selection.contains(entry.id), isHighlighted: highlighted == entry.id || tools.search.marks(entry.id),
            isStarred: tools.starred.contains(entry.id),
            selects: !selection.isEmpty, player: tools.player,
            onSelect: { selection.formSymmetricDifference([entry.id]) },
            onReply: allowed.canReply && isReadable ? {
                tools.replyTarget = ReplyTarget(id: entry.id, author: author(of: entry), content: message.content)
            } : nil,
            onReact: allowed.onReact.map { react in { react($0, entry.id) } },
            onQuote: flash,
            onKeepSticker: { sticker in Task { await tools.keep(sticker) } }
        )
        .messageEntrance(isNew: arrivals.fresh.contains(entry.id), isOutgoing: message.isOutgoing)
        .anchorPreference(key: RoomSelection.self, value: .bounds) { selection == [entry.id] ? $0 : nil }
    }

    private func author(of entry: RoomEntry) -> String { entry.message.isOutgoing ? strings(.youLabel) : entry.author }

    private func quote(for entry: RoomEntry) -> MessageQuote? {
        guard let id = entry.message.content.replyTo else { return nil }
        guard let original = entries.first(where: { $0.id == id }) else {
            return MessageQuote(id: nil, author: "", text: model.strings(.originalUnavailable))
        }
        return MessageQuote(id: id, author: author(of: original), text: model.strings.body(of: original.message.content))
    }

    private func reactions(for entry: RoomEntry, near anchor: Anchor<CGRect>) -> some View {
        GeometryReader { proxy in
            let bounds = proxy[anchor], height: CGFloat = 56, gap: CGFloat = 6
            let above = bounds.minY - height - gap
            QuickReactionBar(active: entry.message.ownReaction) { emoji in
                selection = []
                allowed.onReact?(emoji, entry.id)
            }
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .offset(y: min(max(above >= 0 ? above : bounds.maxY + gap, 0), max(proxy.size.height - height, 0)))
        }
    }

    private func scrollButton(_ scroll: ScrollViewProxy) -> some View {
        Button { withAnimation { scroll.scrollTo("end", anchor: .bottom) } } label: {
            Icon(.keyboardArrowDown, size: 24)
                .foregroundStyle(palette.onBackground.color)
                .frame(width: 44, height: 44)
                .background(palette.surfaceContainerHigh.color, in: Circle())
                .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
        }
        .buttonStyle(StadePressStyle())
        .padding(14)
        .transition(.scale(scale: 0.7).combined(with: .opacity))
        .accessibilityLabel(model.strings(.scrollToBottom))
        .accessibilityIdentifier("scrollToBottom")
    }

    private func flash(_ id: String) {
        highlighted = nil
        Task {
            withAnimation { highlighted = id }
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation { if highlighted == id { highlighted = nil } }
        }
    }
}

private struct RoomEnd: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct RoomSelection: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

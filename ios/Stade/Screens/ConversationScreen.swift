import StadeKit
import StadeUI
import SwiftUI

struct ConversationScreen: View {
    private static let farFromEnd: CGFloat = 420
    private static let space = "conversation"

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var conversation = Conversation()
    @State private var hasLoaded = false
    @State private var tools: ConversationTools?
    @State private var selection = Set<String>()
    @State private var highlighted: String?
    @State private var choosesDuration = false
    @State private var confirmsStop = false
    @State private var deletes: ChatSummary?
    @State private var pull: CGFloat = 0
    @State private var isFar = false
    let contactID: String
    var isPanel = false
    var target: String?

    private var chat: ChatSummary? { model.snapshot.chats.first { $0.id == contactID } }
    private var nickname: String { chat?.nickname ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            if selection.isEmpty { topBar } else { selectionBar }
            if let deadline = conversation.vanishing?.deadline { VanishBanner(deadline: deadline) }
            if let tools { messages(tools) } else { Spacer() }
            if pull > 0 { VanishPull(progress: pull) }
            if let tools { ConversationComposer(tools: tools) { Task { await reload() } } }
        }
        .background(palette.surface.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(nickname)
        .contactActions(selected: .constant(nil), deleting: $deletes)
        .bottomSheet(isPresented: $choosesDuration) { durations }
        .confirmation(
            model.strings(.vanishStopTitle), message: model.strings(.vanishStopBody), icon: .schedule,
            isPresented: $confirmsStop, confirm: model.strings(.vanishStop), cancel: model.strings(.cancel)
        ) { change { try await $0.stopVanishing(in: contactID) } }
        .chatNotice(Binding { tools?.notice } set: { tools?.notice = $0 })
        .onAppear { if tools == nil { tools = model.tools(for: .contact(contactID)) } }
        .task { await tools?.open() }
        .onDisappear { Task { [tools] in await tools?.leave() } }
        .task(id: model.revision) { await reload() }
        .task(id: conversation.vanishing?.deadline) { await expire() }
    }

    private var topBar: some View {
        TopBar(onBack: isPanel ? nil : { model.back() }) {
            Button { model.open(.profile(contactID)) } label: {
                HStack(spacing: 10) {
                    if let chat { Avatar(name: chat.nickname, key: chat.signingKey, size: 36) }
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(nickname).typography(.titleMedium)
                            if chat?.isVerified == true { VerifiedMark(size: 14) }
                        }
                        if let chat, chat.presence != .unknown {
                            HStack(spacing: 5) {
                                Circle().fill(chat.isConnected ? palette.online : palette.offline).frame(width: 7, height: 7)
                                Text(model.strings(chat.isConnected ? .online : .offline))
                                    .typography(.labelSmall)
                                    .foregroundStyle(palette.onSurfaceVariant.color)
                            }
                        }
                    }
                    .lineLimit(1)
                }
                .padding(.leading, isPanel ? 0 : 8)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(StadePressStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(nickname + ", " + model.strings(.viewProfile))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("contactInfo")
        } actions: {
            Button { deletes = chat } label: {
                Icon(.delete, size: 24).foregroundStyle(palette.error.color).frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .accessibilityLabel(model.strings(.deleteContact))
            .accessibilityIdentifier("deleteChat")
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 0) {
            Button { selection = [] } label: { Icon(.close, size: 24).frame(width: 48, height: 48).contentShape(Rectangle()) }
                .accessibilityLabel(model.strings(.cancelSelection))
                .accessibilityIdentifier("cancelSelection")
            BarTitle(text: model.strings(.selected, selection.count), style: .titleMedium)
                .padding(.leading, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let copied = selected.flatMap({ model.copyableText($0.content) }) {
                Button {
                    model.copy(copied)
                    selection = []
                } label: { Icon(.contentCopy, size: 24).frame(width: 48, height: 48).contentShape(Rectangle()) }
                    .accessibilityLabel(model.strings(.copyMessage))
                    .accessibilityIdentifier("copyMessage")
            }
        }
        .buttonStyle(StadePressStyle())
        .foregroundStyle(palette.onBackground.color)
        .padding(.horizontal, 4)
        .frame(minHeight: 64)
        .background(palette.surface.color, ignoresSafeAreaEdges: .top)
    }

    private var selected: ChatMessage? {
        selection.count == 1 ? conversation.messages.first { selection.contains($0.id) } : nil
    }

    private func messages(_ tools: ConversationTools) -> some View {
        GeometryReader { area in
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 0) {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(conversation.messages.enumerated()), id: \.element.id) { index, message in
                                row(message, after: index > 0 ? conversation.messages[index - 1] : nil, tools, scroll)
                            }
                        }
                        Color.clear.frame(height: 1).id("end").background {
                            GeometryReader { proxy in
                                Color.clear.preference(key: EndOffset.self, value: proxy.frame(in: .named(Self.space)).maxY)
                            }
                        }
                    }
                    .background { PullObserver(onPull: pulled) }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 12)
                    .frame(minHeight: area.size.height, alignment: .top)
                }
                .defaultScrollAnchor(.bottom)
                .scrollBounceBehavior(.always)
                .scrollDismissesKeyboard(.interactively)
                .coordinateSpace(.named(Self.space))
                .onPreferenceChange(EndOffset.self) { end in
                    MainActor.assumeIsolated { scrolled(end: end, height: area.size.height) }
                }
                .overlay { if hasLoaded, conversation.messages.isEmpty { empty } }
                .overlay(alignment: .bottomTrailing) { if isFar { scrollButton(scroll) } }
                .overlayPreferenceValue(SelectedBounds.self) { anchor in
                    if let anchor, let selected { reactions(for: selected, near: anchor) }
                }
                .onChange(of: conversation.messages.last?.id) { _, _ in
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { scroll.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: hasLoaded) { _, _ in if let target { show(target, scroll) } }
            }
        }
        .background { ChatWallpaper() }
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: model.strings(conversation.vanishing == nil ? .vanishPrompt : .vanishStopTitle), askAboutVanishing)
        .accessibilityIdentifier("messageList")
    }

    private func row(_ message: ChatMessage, after previous: ChatMessage?, _ tools: ConversationTools, _ scroll: ScrollViewProxy) -> some View {
        MessageBubble(
            message: BubbleMessage(message, from: nickname), author: nickname, quote: quote(for: message),
            isTight: previous.map { $0.isOutgoing == message.isOutgoing && message.timestamp - $0.timestamp < 60_000 } ?? false,
            isSelected: selection.contains(message.id), isHighlighted: highlighted == message.id,
            isStarred: tools.starred.contains(message.id), selects: !selection.isEmpty, player: tools.player,
            onSelect: { selection.formSymmetricDifference([message.id]) },
            onReply: {
                tools.replyTarget = ReplyTarget(
                    id: message.id, author: message.isOutgoing ? model.strings(.you) : nickname, content: message.content
                )
            },
            onReact: { react(with: $0, to: message) },
            onQuote: { target in show(target, scroll) },
            onKeepSticker: { sticker in Task { await tools.keep(sticker) } }
        )
        .anchorPreference(key: SelectedBounds.self, value: .bounds) { selection == [message.id] ? $0 : nil }
    }

    private func reactions(for message: ChatMessage, near anchor: Anchor<CGRect>) -> some View {
        GeometryReader { proxy in
            let bounds = proxy[anchor], height: CGFloat = 56, gap: CGFloat = 6
            let above = bounds.minY - height - gap
            QuickReactionBar(active: message.ownReaction) { emoji in
                selection = []
                react(with: emoji, to: message)
            }
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .offset(y: min(max(above >= 0 ? above : bounds.maxY + gap, 0), max(proxy.size.height - height, 0)))
        }
    }

    private var empty: some View {
        VStack(spacing: 0) {
            if let chat { Avatar(name: chat.nickname, key: chat.signingKey, size: 64).padding(.bottom, 16) }
            Text(model.strings(.conversationEmpty)).typography(.titleMedium)
            Text(model.strings(.sendFirstMessage))
                .typography(.bodyMedium)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .padding(.top, 4)
        }
        .padding(32)
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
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

    private var durations: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.strings(.vanishTitle))
                .typography(.titleMedium)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .accessibilityAddTraits(.isHeader)
            ForEach(VanishDuration.options, id: \.self) { duration in
                Button {
                    choosesDuration = false
                    change { try await $0.startVanishing(in: contactID, for: duration) }
                } label: {
                    HStack(spacing: 16) {
                        Icon(.schedule, size: 24).foregroundStyle(palette.onSurfaceVariant.color).accessibilityHidden(true)
                        Text(model.strings.duration(duration)).typography(.bodyLarge).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(StadePressStyle())
            }
        }
        .padding(.bottom, 12)
    }

    private func scrolled(end: CGFloat, height: CGFloat) {
        let far = end - height > Self.farFromEnd
        if far != isFar { withAnimation(.easeOut(duration: 0.15)) { isFar = far } }
    }

    private func pulled(_ distance: CGFloat, isReleased: Bool) {
        let progress = selection.isEmpty && hasLoaded ? min(max(distance / VanishPull.threshold, 0), 1) : 0
        if isReleased {
            withAnimation(.easeOut(duration: 0.18)) { pull = 0 }
            if progress >= 1 { askAboutVanishing() }
        } else if progress != pull {
            pull = progress
        }
    }

    private func askAboutVanishing() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if conversation.vanishing == nil { choosesDuration = true } else { confirmsStop = true }
    }

    private func show(_ target: String, _ scroll: ScrollViewProxy) {
        withAnimation { scroll.scrollTo(target, anchor: .center) }
        withAnimation { highlighted = target }
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            withAnimation { if highlighted == target { highlighted = nil } }
        }
    }

    private func quote(for message: ChatMessage) -> MessageQuote? {
        guard let target = message.content.replyTo else { return nil }
        guard let original = conversation.messages.first(where: { $0.id == target }) else {
            return MessageQuote(id: nil, author: "", text: model.strings(.originalUnavailable))
        }
        return MessageQuote(
            id: target, author: original.isOutgoing ? model.strings(.you) : nickname, text: model.strings.body(of: original.content)
        )
    }

    private func react(with emoji: String, to message: ChatMessage) {
        change { try await $0.react(with: emoji, to: message.id, in: contactID) }
    }

    private func change(_ operation: @escaping @Sendable (StadeSession) async throws -> Void) {
        Task {
            await model.perform(operation)
            await reload()
        }
    }

    private func reload() async {
        guard let loaded = await model.perform({ try await $0.conversation(with: contactID) }) else { return }
        conversation = loaded
        hasLoaded = true
        let known = Set(loaded.messages.map(\.id))
        if let target = tools?.replyTarget, !known.contains(target.id) { tools?.replyTarget = nil }
        if !selection.isSubset(of: known) { selection.formIntersection(known) }
        if (chat?.unread ?? 0) > 0 { await model.perform { try await $0.markRead(contactID) } }
    }

    private func expire() async {
        guard let deadline = conversation.vanishing?.deadline else { return }
        let remaining = Double(deadline) / 1000 - Date().timeIntervalSince1970
        guard (try? await Task.sleep(for: .seconds(max(0, remaining) + 0.05))) != nil else { return }
        await reload()
    }
}

private struct EndOffset: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct SelectedBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

struct PullObserver: UIViewRepresentable {
    let onPull: (CGFloat, Bool) -> Void

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ probe: Probe, context: Context) { probe.onPull = onPull }

    static func distance(offset: CGFloat, height: CGFloat, content: CGFloat, top: CGFloat, bottom: CGFloat) -> CGFloat {
        max(offset - max(content + bottom - height, -top), 0)
    }

    final class Probe: UIView {
        var onPull: (CGFloat, Bool) -> Void = { _, _ in }
        private weak var observed: UIScrollView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            observed?.panGestureRecognizer.removeTarget(self, action: nil)
            observed = nil
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            observed = ancestor as? UIScrollView
            observed?.panGestureRecognizer.addTarget(self, action: #selector(panned))
        }

        @objc private func panned(_ recognizer: UIPanGestureRecognizer) {
            guard let scroll = observed else { return }
            let distance = PullObserver.distance(
                offset: scroll.contentOffset.y, height: scroll.bounds.height, content: scroll.contentSize.height,
                top: scroll.adjustedContentInset.top, bottom: scroll.adjustedContentInset.bottom
            )
            switch recognizer.state {
            case .changed: onPull(distance, false)
            case .ended: onPull(distance, true)
            case .cancelled, .failed: onPull(0, true)
            default: break
            }
        }
    }
}

struct ChatWallpaper: View {
    private static let wideThreshold: CGFloat = 600

    @Environment(\.stadePalette) private var palette

    var body: some View {
        Canvas { context, size in
            var pattern = context.resolve(Image("ChatPattern"))
            pattern.shading = .color(palette.onSurfaceVariant.color.opacity(0.10))
            let tile: CGFloat = size.width >= Self.wideThreshold ? 760 : 560
            for left in stride(from: 0, to: size.width, by: tile) {
                for top in stride(from: 0, to: size.height, by: tile) {
                    context.draw(pattern, in: CGRect(x: left, y: top, width: tile, height: tile))
                }
            }
        }
        .background(palette.surfaceContainerLow.color)
        .accessibilityHidden(true)
    }
}

private struct VanishPull: View {
    static let threshold: CGFloat = 90

    @Environment(\.stadePalette) private var palette
    let progress: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(palette.surfaceContainerHighest.color, lineWidth: 3)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(palette.primary.color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Icon(.schedule, size: 16).foregroundStyle(palette.onSurfaceVariant.color)
        }
        .frame(width: 40, height: 40)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .frame(height: 0, alignment: .bottom)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct VanishBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let deadline: Int64

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let remaining = Int((Double(deadline) / 1000 - timeline.date.timeIntervalSince1970).rounded(.up))
            HStack(spacing: 8) {
                Icon(.schedule, size: 16).accessibilityHidden(true)
                Text(model.strings(.vanishActive, model.strings.remaining(max(0, remaining))))
                    .typography(.labelLarge)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(palette.onBackground.color)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            palette.surfaceContainerHigh.color, in: UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("vanishBanner")
    }
}

struct QuickReactionBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let active: String?
    let onPick: (String) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(MessageBubble.quickReactions, id: \.self) { emoji in
                Button { onPick(emoji) } label: {
                    Text(emoji)
                        .font(.system(size: 22))
                        .frame(width: 40, height: 40)
                        .background(emoji == active ? palette.primary.color.opacity(0.18) : .clear, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(StadePressStyle())
                .accessibilityLabel(model.strings(emoji == active ? .removeReaction : .reactWith, emoji))
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .background(palette.surfaceContainerHighest.color, in: RoundedRectangle(cornerRadius: 26))
        .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
        .transition(.scale(scale: 0.7, anchor: .bottom).combined(with: .opacity))
    }
}

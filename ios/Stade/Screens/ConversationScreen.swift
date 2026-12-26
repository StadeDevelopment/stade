import StadeKit
import PhotosUI
import StadeUI
import SwiftUI

struct ConversationScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var conversation = Conversation()
    @State private var draft = ""
    @State private var replyTarget: ChatMessage?
    @State private var error: MessageFailure?
    @State private var showsInfo = false
    @State private var confirmsStop = false
    @State private var picked: PhotosPickerItem?
    @State private var photo: MessageImage?
    @State private var photoFailed = false
    @FocusState private var isWriting: Bool
    let contactID: String

    private var chat: ChatSummary? { model.snapshot.chats.first { $0.id == contactID } }
    private var nickname: String { chat?.nickname ?? "" }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 6) {
                    if sizeClass != .regular { ConnectionNotice().padding(.bottom, 8) }
                    if conversation.messages.isEmpty {
                        StadeEmptyState(
                            systemImage: "lock.fill",
                            title: model.strings(.conversationEmpty), message: model.strings(.conversationEmptyBody)
                        )
                    }
                    ForEach(conversation.messages) { message in
                        MessageBubble(
                            message: message, nickname: nickname, quote: quote(for: message),
                            onReply: { reply(to: message) }, onReact: { react(with: $0, to: message) },
                            onQuote: { target in withAnimation { scroll.scrollTo(target, anchor: .center) } }
                        )
                    }
                }
                .frame(maxWidth: 720)
                .padding(16)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(conversation.messages.isEmpty ? .top : .bottom)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(palette.background.color)
        .safeAreaInset(edge: .bottom) { composer }
        .navigationTitle(nickname)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                vanishMenu
                Button { showsInfo = true } label: { Image(systemName: "info.circle") }
                    .accessibilityLabel(model.strings(.contactInfo))
                    .accessibilityIdentifier("contactInfo")
            }
        }
        .sheet(isPresented: $showsInfo) { ContactScreen(contactID: contactID) }
        .alert(model.strings(.vanishTitle), isPresented: $confirmsStop) {
            Button(model.strings(.vanishStop), role: .destructive) { change { try await $0.stopVanishing(in: contactID) } }
            Button(model.strings(.cancel), role: .cancel) {}
        } message: {
            Text(model.strings(.vanishStopBody))
        }
        .task(id: model.revision) { await reload() }
        .task(id: conversation.vanishing?.deadline) { await expire() }
    }

    @ViewBuilder private var vanishMenu: some View {
        if conversation.vanishing == nil {
            Menu {
                Section(model.strings(.vanishTitle)) {
                    ForEach(VanishDuration.options, id: \.self) { duration in
                        Button(model.strings.duration(duration)) {
                            change { try await $0.startVanishing(in: contactID, for: duration) }
                        }
                    }
                }
            } label: { Image(systemName: "timer") }
            .accessibilityLabel(model.strings(.vanishTitle))
            .accessibilityIdentifier("vanish")
        } else {
            Button { confirmsStop = true } label: { Image(systemName: "timer.circle.fill") }
                .accessibilityLabel(model.strings(.vanishTitle) + ", " + model.strings(.vanishStop))
                .accessibilityIdentifier("vanish")
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let deadline = conversation.vanishing?.deadline { VanishBanner(deadline: deadline) }
            if let replyTarget { replyBanner(replyTarget) }
            if let error, error != .empty {
                ErrorText(text: model.strings(error == .tooLong ? .messageTooLong : error == .reserved ? .messageReserved : .operationFailed))
            }
            if photoFailed { ErrorText(text: model.strings(.photoUnreadable)) }
            if let photo { PhotoDraft(image: photo) { self.photo = nil } }
            HStack(alignment: .bottom, spacing: 8) {
                PhotosPicker(selection: $picked, matching: .images) {
                    Image(systemName: "photo").font(.title3).frame(width: 44, height: 48).contentShape(Rectangle())
                }
                .contentShape(.accessibility, Rectangle())
                .buttonStyle(StadePressStyle())
                .accessibilityLabel(model.strings(.photoChoose))
                .accessibilityIdentifier("choosePhoto")
                TextField(model.strings(.messagePlaceholder), text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($isWriting)
                    .padding(.vertical, 12)
                    .modifier(StadeFieldBackground())
                    .accessibilityLabel(model.strings(.messagePlaceholder))
                    .accessibilityIdentifier("composer")
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.headline)
                        .foregroundStyle(palette.onPrimary.color)
                        .frame(width: 48, height: 48)
                        .background(palette.primary.color, in: Circle())
                }
                .buttonStyle(StadePressStyle())
                .disabled(!canSend)
                .opacity(canSend ? 1 : 0.4)
                .accessibilityLabel(model.strings(.send))
                .accessibilityIdentifier("send")
            }
        }
        .frame(maxWidth: 720)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(palette.background.color)
        .task(id: picked) { await preparePhoto() }
    }

    private var canSend: Bool { photo != nil || !draft.allSatisfy(\.isWhitespace) }

    private func preparePhoto() async {
        guard let picked else { return }
        photoFailed = false
        let contents = try? await picked.loadTransferable(type: Data.self)
        let prepared = await Task.detached { contents.flatMap { try? MessageImage(preparing: $0) } }.value
        guard !Task.isCancelled else { return }
        photo = prepared
        photoFailed = prepared == nil
        self.picked = nil
    }

    private func replyBanner(_ target: ChatMessage) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrowshape.turn.up.left.fill").quiet().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.strings(.replyingTo, author(of: target))).font(StadeFont.label)
                Text(model.strings.body(of: target.content)).font(StadeFont.bodySmall).quiet().lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("replyBanner")
            Button { replyTarget = nil } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                .accessibilityLabel(model.strings(.cancelReply))
                .accessibilityIdentifier("cancelReply")
        }
        .padding(.leading, 12)
    }

    private func author(of message: ChatMessage) -> String { message.isOutgoing ? model.strings(.you) : nickname }

    private func quote(for message: ChatMessage) -> MessageQuote? {
        guard let target = message.content.replyTo else { return nil }
        guard let original = conversation.messages.first(where: { $0.id == target }) else {
            return MessageQuote(id: nil, author: "", text: model.strings(.originalUnavailable))
        }
        return MessageQuote(id: target, author: author(of: original), text: model.strings.body(of: original.content))
    }

    private func reply(to message: ChatMessage) {
        replyTarget = message
        isWriting = true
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
        if let target = replyTarget, !loaded.messages.contains(where: { $0.id == target.id }) { replyTarget = nil }
        if (chat?.unread ?? 0) > 0 { await model.perform { try await $0.markRead(contactID) } }
    }

    private func expire() async {
        guard let deadline = conversation.vanishing?.deadline else { return }
        let remaining = Double(deadline) / 1000 - Date().timeIntervalSince1970
        guard (try? await Task.sleep(for: .seconds(max(0, remaining) + 0.05))) != nil else { return }
        await reload()
    }

    private func send() {
        let text = draft, target = replyTarget, image = photo
        draft = ""
        replyTarget = nil
        photo = nil
        Task {
            error = await model.send(text, with: image, to: contactID, replyingTo: target?.id)
            if error != nil, draft.isEmpty, photo == nil { (draft, replyTarget, photo) = (text, target, image) }
            await reload()
        }
    }
}

private struct VanishBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let deadline: Int64

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let remaining = Int((Double(deadline) / 1000 - timeline.date.timeIntervalSince1970).rounded(.up))
            Label(model.strings(.vanishActive, model.strings.remaining(max(0, remaining))), systemImage: "timer")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(StadeFont.bodySmall)
        .foregroundStyle(palette.onSecondaryContainer.color)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.secondaryContainer.color, in: RoundedRectangle(cornerRadius: StadeRadius.medium))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("vanishBanner")
    }
}

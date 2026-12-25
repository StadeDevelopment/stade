import StadeKit
import StadeUI
import SwiftUI

struct ChatsScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.chatPath) {
            Screen {
                OfflineNotice().padding(.vertical, 8)
                if model.snapshot.chats.isEmpty {
                    StadeEmptyState(
                        systemImage: "bubble.left.and.bubble.right",
                        title: model.strings(.noChatsTitle), message: model.strings(.noChatsBody)
                    )
                    Button(model.strings(.addContact)) { model.tab = .add }
                        .buttonStyle(StadeFilledButtonStyle())
                        .accessibilityIdentifier("addFirstContact")
                } else {
                    ForEach(Array(model.snapshot.chats.enumerated()), id: \.element.id) { index, chat in
                        NavigationLink(value: chat.id) {
                            StadeRow(
                                title: chat.nickname,
                                subtitle: chat.preview.map(model.strings.preview) ?? model.strings(.conversationEmpty),
                                systemImage: chat.isVerified ? "person.fill.checkmark" : "person.fill",
                                position: .at(index, of: model.snapshot.chats.count)
                            ) { trailing(chat) }
                        }
                        .buttonStyle(StadePressStyle())
                        .accessibilityIdentifier("chat")
                    }
                }
            }
            .navigationTitle(model.strings(.tabChats))
            .navigationDestination(for: String.self) { ConversationScreen(contactID: $0) }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { model.lockNow() } label: { Image(systemName: "lock.fill") }
                        .accessibilityLabel(model.strings(.lockNow))
                        .accessibilityIdentifier("lockNow")
                }
            }
        }
    }

    @ViewBuilder private func trailing(_ chat: ChatSummary) -> some View {
        if chat.unread > 0 {
            Text("\(chat.unread)")
                .font(StadeFont.label)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.primary.opacity(0.12), in: Capsule())
                .accessibilityLabel(model.strings.plural(.unread, chat.unread))
        } else {
            Chevron()
        }
    }
}

struct ConversationScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var messages = [ChatMessage]()
    @State private var draft = ""
    @State private var error: MessageFailure?
    @State private var showsInfo = false
    let contactID: String

    private var chat: ChatSummary? { model.snapshot.chats.first { $0.id == contactID } }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                OfflineNotice().padding(.bottom, 8)
                if messages.isEmpty {
                    StadeEmptyState(
                        systemImage: "lock.fill",
                        title: model.strings(.conversationEmpty), message: model.strings(.conversationEmptyBody)
                    )
                }
                ForEach(messages) { MessageBubble(message: $0) }
            }
            .frame(maxWidth: 720)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(messages.isEmpty ? .top : .bottom)
        .scrollDismissesKeyboard(.interactively)
        .background(palette.background.color)
        .safeAreaInset(edge: .bottom) { composer }
        .navigationTitle(chat?.nickname ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showsInfo = true } label: { Image(systemName: "info.circle") }
                    .accessibilityLabel(model.strings(.contactInfo))
                    .accessibilityIdentifier("contactInfo")
            }
        }
        .sheet(isPresented: $showsInfo) { ContactScreen(contactID: contactID) }
        .task {
            await reload()
            await model.perform { try await $0.markRead(contactID) }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error, error != .empty {
                ErrorText(text: model.strings(error == .tooLong ? .messageTooLong : error == .reserved ? .messageReserved : .operationFailed))
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(model.strings(.messagePlaceholder), text: $draft, axis: .vertical)
                    .lineLimit(1...6)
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
                .disabled(draft.allSatisfy(\.isWhitespace))
                .opacity(draft.allSatisfy(\.isWhitespace) ? 0.4 : 1)
                .accessibilityLabel(model.strings(.send))
                .accessibilityIdentifier("send")
            }
        }
        .frame(maxWidth: 720)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(palette.background.color)
    }

    private func reload() async {
        if let loaded = await model.perform({ try await $0.messages(with: contactID) }) { messages = loaded }
    }

    private func send() {
        let text = draft
        draft = ""
        Task {
            error = await model.send(text, to: contactID)
            if error != nil, draft.isEmpty { draft = text }
            await reload()
        }
    }
}

private struct MessageBubble: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let message: ChatMessage

    var body: some View {
        let body = model.strings.body(of: message.content)
        VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
            Text(body)
                .foregroundStyle(message.isOutgoing ? palette.onPrimary.color : palette.onBackground.color)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    message.isOutgoing ? palette.primary.color : palette.surfaceContainerHigh.color,
                    in: RoundedRectangle(cornerRadius: StadeRadius.field)
                )
                .contextMenu {
                    Button { model.copy(body) } label: { Label(model.strings(.copyMessage), systemImage: "doc.on.doc") }
                }
            HStack(spacing: 4) {
                Text(time)
                if let status { Label(model.strings(status.text), systemImage: status.symbol) }
            }
            .font(.caption2)
            .foregroundStyle(palette.onSurfaceVariant.color)
        }
        .frame(maxWidth: .infinity, alignment: message.isOutgoing ? .trailing : .leading)
        .padding(message.isOutgoing ? .leading : .trailing, 48)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("message")
    }

    private var time: String {
        Date(timeIntervalSince1970: Double(message.timestamp) / 1000)
            .formatted(.dateTime.day().month().hour().minute().locale(model.language.locale))
    }

    private var status: (text: TextKey, symbol: String)? {
        switch message.state {
        case .waitingForSession, .sealed: (.messageNotSent, "clock")
        case .delivered: (.messageDelivered, "checkmark")
        case .received: nil
        }
    }
}

struct ContactScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var detail: ContactDetail?
    @State private var name = ""
    @State private var renames = false
    @State private var confirmsDelete = false
    @State private var scans = false
    let contactID: String

    var body: some View {
        NavigationStack {
            Screen {
                if let detail { rows(detail) }
            }
            .navigationTitle(detail?.nickname ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.strings(.close)) { dismiss() }.accessibilityIdentifier("close")
                }
            }
        }
        .task { await reload() }
        .sheet(isPresented: $scans) {
            VerificationScreen(contactID: contactID, nickname: detail?.nickname ?? "") { Task { await reload() } }
        }
        .alert(model.strings(.rename), isPresented: $renames) {
            TextField(model.strings(.contactName), text: $name).accessibilityIdentifier("newName")
            Button(model.strings(.save)) {
                let name = name
                change { try await $0.rename(contactID, to: name) }
            }
            Button(model.strings(.cancel), role: .cancel) {}
        }
        .alert(model.strings(.deleteContact), isPresented: $confirmsDelete) {
            Button(model.strings(.deleteContact), role: .destructive, action: delete)
            Button(model.strings(.cancel), role: .cancel) {}
        } message: {
            Text(model.strings(.deleteContactBody))
        }
    }

    @ViewBuilder private func rows(_ detail: ContactDetail) -> some View {
        StadeSectionLabel(model.strings(.safetyNumber))
        Text(detail.safetyNumber)
            .font(.body.monospaced())
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .minimumScaleFactor(0.4)
            .frame(maxWidth: .infinity)
            .padding(20)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: StadeRadius.large))
            .accessibilityIdentifier("safetyNumber")
        Text(model.strings(.safetyNumberNote)).font(StadeFont.bodySmall).foregroundStyle(.secondary).padding(12)
        ToggleRow(
            title: model.strings(detail.isVerified ? .verified : .verify), systemImage: "checkmark.shield.fill",
            isOn: Binding { detail.isVerified } set: { value in change { try await $0.setVerified(contactID, value) } },
            position: .top, identifier: "verify"
        )
        RowButton(title: model.strings(.scanAction), systemImage: "qrcode.viewfinder", position: .bottom, identifier: "scanStadeID") {
            scans = true
        } trailing: { Chevron() }
        StadeSectionLabel(model.strings(.contactInfo))
        StadeIDRow(title: model.strings(.stadeID), stadeID: detail.id) { model.copy(detail.id) }
        StadeRow(
            title: model.strings(detail.hasSession ? .sessionReady : .waitingForFirstConnection),
            subtitle: detail.addressCount == 0 ? model.strings(.addressesNone) : model.strings.plural(.addresses, detail.addressCount),
            systemImage: "antenna.radiowaves.left.and.right", position: .middle
        )
        RowButton(title: model.strings(.rename), systemImage: "pencil", position: .middle, identifier: "rename") {
            name = detail.nickname
            renames = true
        } trailing: { Chevron() }
        RowButton(
            title: model.strings(.deleteContact), systemImage: "trash.fill", position: .bottom,
            destructive: true, identifier: "deleteContact"
        ) { confirmsDelete = true } trailing: { EmptyView() }
    }

    private func reload() async { detail = await model.perform { try await $0.contact(contactID) } ?? nil }

    private func change(_ operation: @escaping @Sendable (StadeSession) async throws -> Void) {
        Task {
            await model.perform(operation)
            await reload()
        }
    }

    private func delete() {
        Task {
            guard await model.perform({ try await $0.removeContact(contactID) }) != nil else { return }
            dismiss()
            model.chatPath = []
        }
    }
}

struct StadeIDRow: View {
    let title: String
    let stadeID: String
    let action: () -> Void

    var body: some View {
        RowButton(
            title: title, subtitle: stadeID, systemImage: "number", position: .top, identifier: "contactStadeID", action: action
        ) {
            Image(systemName: "doc.on.doc").foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.25)
    }
}

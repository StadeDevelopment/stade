import StadeKit
import StadeUI
import SwiftUI

struct ChatsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if sizeClass == .regular { columns } else { stack }
    }

    private var stack: some View {
        @Bindable var model = model
        return NavigationStack(path: $model.chatPath) {
            list(isSidebar: false).navigationDestination(for: String.self) { contactID in
                ConversationScreen(contactID: contactID).toolbar(.hidden, for: .tabBar)
            }
        }
    }

    private var columns: some View {
        NavigationSplitView {
            list(isSidebar: true).navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 440)
        } detail: {
            NavigationStack {
                if let contactID = model.chatPath.last {
                    ConversationScreen(contactID: contactID).id(contactID)
                } else {
                    Screen {
                        StadeEmptyState(
                            systemImage: "bubble.left.and.bubble.right", title: model.strings(.chooseChat),
                            message: model.strings(.conversationEmptyBody)
                        )
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    private func list(isSidebar: Bool) -> some View {
        Screen {
            ConnectionNotice().padding(.vertical, 8)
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
                    ChatRow(
                        chat: chat, position: .at(index, of: model.snapshot.chats.count),
                        isSelected: isSidebar && model.chatPath.last == chat.id
                    ) { model.chatPath = [chat.id] }
                }
            }
        }
        .navigationTitle(model.strings(.tabChats))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { model.lockNow() } label: { Image(systemName: "lock.fill") }
                    .accessibilityLabel(model.strings(.lockNow))
                    .accessibilityIdentifier("lockNow")
            }
        }
    }
}

private struct ChatRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let chat: ChatSummary
    let position: GroupPosition
    let isSelected: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            StadeRow(
                title: chat.nickname,
                subtitle: chat.preview.map(model.strings.preview) ?? model.strings(.conversationEmpty),
                systemImage: chat.isVerified ? "person.fill.checkmark" : "person.fill",
                position: position
            ) { trailing }
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: StadeRadius.large).strokeBorder(palette.primary.color, lineWidth: 2)
                }
            }
        }
        .buttonStyle(StadePressStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("chat")
    }

    private var label: String {
        var parts = [chat.nickname]
        if chat.isVerified { parts.append(model.strings(.verified)) }
        if chat.isConnected { parts.append(model.strings(.connected)) }
        if chat.unread > 0 { parts.append(model.strings.plural(.unread, chat.unread)) }
        parts.append(chat.preview.map(model.strings.preview) ?? model.strings(.conversationEmpty))
        return parts.joined(separator: ", ")
    }

    private var trailing: some View {
        HStack(spacing: 8) {
            if chat.isConnected { Image(systemName: "wifi").font(.footnote).foregroundStyle(StadeSignal.excellent) }
            if chat.unread > 0 {
                Text("\(chat.unread)")
                    .font(StadeFont.label)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.primary.opacity(0.12), in: Capsule())
            } else {
                Chevron()
            }
        }
    }
}

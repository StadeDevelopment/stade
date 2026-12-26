import StadeKit
import StadeUI
import SwiftUI

struct GroupScreen: View {
    private static let firstPage = 40

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @State private var tools: ConversationTools?
    @State private var detail: GroupDetail?
    @State private var entries = [RoomEntry]()
    @State private var hasLoaded = false
    @State private var addsMembers = false
    @State private var picksWallpaper = false
    @State private var confirmsLeaving = false
    let groupID: String
    var isPanel = false
    var target: String?

    private var group: GroupSummary? { model.group(groupID) }
    private var isCreator: Bool { group?.isCreator == true }

    var body: some View {
        VStack(spacing: 0) {
            if let tools {
                RoomMessages(
                    tools: tools, entries: entries, hasLoaded: hasLoaded, target: target,
                    allowed: RoomActionsAllowed(canDelete: true, canReply: true, onReact: react),
                    onChanged: { Task { await reload() } }
                ) { topBar(tools) } notice: { EmptyView() } empty: { empty }
                ConversationComposer(tools: tools) { Task { await reload() } }
            } else {
                Spacer()
            }
        }
        .background(palette.surface.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(group?.name ?? "")
        .chatNotice(Binding { tools?.notice } set: { tools?.notice = $0 })
        .dialog(isPresented: $addsMembers) {
            ContactPicker(
                title: strings(.addMembersTitle), hint: strings(.addMembersHint), action: strings(.addMembersAction),
                excluded: Set(detail?.members.map(\.id) ?? []), onCancel: { addsMembers = false }, onChoose: add
            )
        }
        .confirmation(
            strings(isCreator ? .deleteGroupTitle : .leaveGroupTitle), message: strings(isCreator ? .deleteGroupBody : .leaveGroupBody),
            icon: isCreator ? .delete : .logout, isPresented: $confirmsLeaving,
            confirm: strings(isCreator ? .delete : .leaveAction), cancel: strings(.cancel)
        ) { if let group { Task { _ = await model.leave(.group(group)) } } }
        .wallpaperPicker(isPresented: $picksWallpaper) { edited in Task { await tools?.setWallpaper(edited) } }
        .onAppear { if tools == nil { tools = model.tools(for: .group(groupID)) } }
        .task { await tools?.open() }
        .onDisappear {
            Task { [tools, model] in
                await tools?.leave()
                await model.perform { try await $0.closeRoom() }
            }
        }
        .task(id: model.revision) { await reload() }
        .closes(room: groupID, exists: group != nil)
    }

    private func topBar(_ tools: ConversationTools) -> some View {
        TopBar(onBack: isPanel ? nil : { model.back() }) {
            Button { model.open(.groupMembers(groupID)) } label: {
                HStack(spacing: 10) {
                    Avatar(group: group?.name ?? "", size: 36)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(group?.name ?? "").typography(.titleMedium, weight: .semibold)
                        Text(strings(.groupMemberCount, group?.memberCount ?? 0))
                            .typography(.labelSmall)
                            .foregroundStyle(palette.onSurfaceVariant.color)
                    }
                    .lineLimit(1)
                }
                .padding(.leading, isPanel ? 0 : 8)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(StadePressStyle())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("groupMembers")
        } actions: {
            Group {
                ChatIconButton(icon: .search, title: strings(.searchInChatAction), size: 24) { tools.search.open() }
                    .accessibilityIdentifier("openSearch")
                menu(tools)
            }
            .foregroundStyle(palette.onSurfaceVariant.color)
        }
    }

    private func menu(_ tools: ConversationTools) -> some View {
        Menu {
            item(.group, .viewMembersAction, "viewMembers") { model.open(.groupMembers(groupID)) }
            if isCreator { item(.personAdd, .addMembersTitle, "addMembers") { addsMembers = true } }
            item(.wallpaper, .chatWallpaperTitle, "chooseWallpaper") { picksWallpaper = true }
            if tools.wallpaper != nil {
                item(.delete, .removeWallpaperAction, "removeWallpaper") { Task { await tools.setWallpaper(nil) } }
            }
            Button(role: .destructive) { confirmsLeaving = true } label: {
                Label { Text(strings(isCreator ? .deleteGroupTitle : .leaveGroupAction)) } icon: { Icon(isCreator ? .delete : .logout, size: 24) }
            }
            .accessibilityIdentifier("leaveGroup")
        } label: {
            Icon(.moreVert, size: 24).frame(width: 44, height: 48).contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityLabel(group?.name ?? "")
        .accessibilityIdentifier("groupMenu")
    }

    private func item(_ icon: StadeIcon, _ title: AppText, _ identifier: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Label { Text(strings(title)) } icon: { Icon(icon, size: 24) } }.accessibilityIdentifier(identifier)
    }

    private var empty: some View {
        VStack(spacing: 0) {
            Icon(.group, size: 32)
                .foregroundStyle(palette.onTertiaryContainer.color)
                .frame(width: 64, height: 64)
                .background(palette.tertiaryContainer.color, in: Circle())
                .padding(.bottom, 10)
            Text(strings(.noMessagesYet)).typography(.titleSmall)
            Text(strings(.sendFirstMessage)).typography(.bodySmall)
        }
        .foregroundStyle(palette.onSurfaceVariant.color)
        .accessibilityElement(children: .combine)
    }

    private func react(_ emoji: String, _ messageID: String) {
        Task {
            await model.perform { try await $0.react(with: emoji, toGroupMessage: messageID) }
            await reload()
        }
    }

    private func add(_ contacts: [String]) {
        addsMembers = false
        Task {
            guard case .success = await model.room({ try await $0.invite(contacts, toGroup: groupID) }) else { return }
            tools?.notice = ChatNotice(text: strings(.membersAdded, contacts.count), kind: .success)
        }
    }

    private func reload() async {
        if !hasLoaded { await load(newest: Self.firstPage) }
        await load(newest: nil)
        if (group?.unread ?? 0) > 0 { await model.perform { try await $0.markRead(group: groupID) } }
        await tools?.refresh()
    }

    private func load(newest limit: Int?) async {
        guard let loaded = await model.perform({ (try await $0.group(groupID), try await $0.groupMessages(groupID, newest: limit)) }),
              let group = loaded.0, let ownID = model.snapshot.identity?.stadeID
        else { return }
        let keys = Dictionary(group.members.map { ($0.id, $0.signingKey) }) { first, _ in first }
        let names = Dictionary(group.members.map { ($0.id, $0.name) }) { first, _ in first }
        detail = group
        let fresh = loaded.1.map { message in
            RoomEntry(
                message: BubbleMessage(message, key: keys[message.senderID] ?? Data(), memberID: ownID, names: names),
                author: message.senderName, senderID: message.senderID
            )
        }
        if fresh != entries { entries = fresh }
        if limit == nil { hasLoaded = true }
    }
}

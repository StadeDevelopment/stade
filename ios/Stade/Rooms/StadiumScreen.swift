import StadeKit
import StadeUI
import SwiftUI

struct StadiumScreen: View {
    private static let firstPage = 40

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @State private var tools: ConversationTools?
    @State private var entries = [RoomEntry]()
    @State private var hasLoaded = false
    @State private var isConnected = true
    @State private var invites = false
    @State private var confirmsLeaving = false
    let stadiumID: String
    var isPanel = false
    var target: String?

    private var stadium: StadiumSummary? { model.stadium(stadiumID) }
    private var isOwner: Bool { stadium?.isOwner == true }

    var body: some View {
        VStack(spacing: 0) {
            if let tools {
                RoomMessages(
                    tools: tools, entries: entries, hasLoaded: hasLoaded, target: target,
                    allowed: RoomActionsAllowed(canDelete: isOwner), onChanged: { Task { await reload() } }
                ) { topBar(tools) } notice: { if stadium != nil, !isOwner, !isConnected { lostConnection } } empty: { EmptyView() }
                if isOwner { ConversationComposer(tools: tools) { Task { await reload() } } }
            } else {
                Spacer()
            }
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(stadium?.name ?? "")
        .chatNotice(Binding { tools?.notice } set: { tools?.notice = $0 })
        .dialog(isPresented: $invites) { if let stadium { StadiumInviteDialog(stadium: stadium) { invites = false } } }
        .confirmation(
            strings(.leaveStadiumConfirmTitle), message: strings(.leaveStadiumConfirmBody), icon: .logout,
            isPresented: $confirmsLeaving, confirm: strings(.leaveAction), cancel: strings(.cancel)
        ) { if let stadium { Task { _ = await model.leave(.stadium(stadium)) } } }
        .onAppear { if tools == nil { tools = model.tools(for: .stadium(stadiumID)) } }
        .task { await tools?.open() }
        .task { await model.perform { try await $0.refreshSubscriberCount(ofStadium: stadiumID) } }
        .onDisappear {
            Task { [tools, model] in
                await tools?.leave()
                await model.perform { try await $0.closeRoom() }
            }
        }
        .task(id: model.revision) { await reload() }
        .closes(room: stadiumID, exists: stadium != nil)
    }

    private func topBar(_ tools: ConversationTools) -> some View {
        TopBar(tone: palette.primaryContainer, onBack: isPanel ? nil : { model.back() }) {
            Button { model.open(.stadiumInfo(stadiumID)) } label: {
                HStack(spacing: 10) {
                    if let stadium { Avatar(stadium: stadium, size: 36) }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(stadium?.name ?? "").typography(.titleMedium)
                        Text(strings(.stadiumSubscriberCount, stadium?.subscriberCount ?? 0)).typography(.labelSmall).opacity(0.7)
                    }
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                }
                .foregroundStyle(palette.onPrimaryContainer.color)
                .padding(.trailing, 10)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(StadePressStyle())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("stadiumInfo")
        } actions: {
            Group {
                ChatIconButton(icon: .search, title: strings(.searchInChatAction), size: 24) { tools.search.open() }
                    .accessibilityIdentifier("openSearch")
                if isOwner {
                    ChatIconButton(icon: .send, title: strings(.inviteAction), size: 24) { invites = true }
                        .accessibilityIdentifier("inviteToStadium")
                    ChatIconButton(icon: .settings, title: strings(.manageStadiumTitle), size: 24) { model.open(.manageStadium(stadiumID)) }
                        .accessibilityIdentifier("manageStadium")
                } else if stadium != nil {
                    ChatIconButton(icon: .logout, title: strings(.leaveStadiumAction), size: 24) { confirmsLeaving = true }
                        .accessibilityIdentifier("leaveStadium")
                }
            }
            .foregroundStyle(palette.onPrimaryContainer.color)
        }
    }

    private var lostConnection: some View {
        HStack(spacing: 10) {
            Icon(.wifiOff, size: 18).accessibilityHidden(true)
            Text(strings(.stadiumConnectionLost)).typography(.bodySmall).frame(maxWidth: .infinity, alignment: .leading)
            Button(strings(.stadiumReconnectAction)) {
                if let stadium { Task { await model.reconnect(to: stadium.creatorID) } }
            }
            .buttonStyle(.action(.text))
            .accessibilityIdentifier("reconnect")
        }
        .foregroundStyle(palette.onErrorContainer.color)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(palette.errorContainer.color)
    }

    private func reload() async {
        if let creatorID = stadium?.creatorID, !isOwner {
            isConnected = await model.perform { await $0.isLinked(to: creatorID) } ?? false
        }
        if !hasLoaded { await load(newest: Self.firstPage) }
        await load(newest: nil)
        await tools?.refresh()
    }

    private func load(newest limit: Int?) async {
        guard let loaded = await model.perform({ try await $0.stadiumMessages(stadiumID, newest: limit) }) else { return }
        let author = stadium?.name ?? ""
        let fresh = loaded.map { RoomEntry(message: BubbleMessage($0), author: author, senderID: $0.stadiumID) }
        if fresh != entries { entries = fresh }
        if limit == nil { hasLoaded = true }
    }
}

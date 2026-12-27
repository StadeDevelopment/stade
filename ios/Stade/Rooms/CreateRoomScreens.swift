import StadeKit
import StadeUI
import SwiftUI

struct CreateGroupScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @State private var name = ""
    @State private var chosen = Set<String>()
    @State private var pictures = [String: Data]()
    @State private var creating = false
    let isEmbedded: Bool

    var body: some View {
        CreationPage(title: strings(.createGroupTitle), isEmbedded: isEmbedded) {
            OutlinedField(title: strings(.groupNameLabel), text: $name, identifier: "groupName", icon: .group, capitalization: .sentences)
            Text(strings(.selectMembersHint))
                .typography(.labelMedium)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .padding(.top, 4)
            LazyVStack(spacing: 0) {
                ForEach(model.snapshot.chats) { ContactChoice(chat: $0, picture: pictures[$0.id], size: 44, chosen: $chosen) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button(action: create) { Text(strings(.createGroupAction)).frame(minHeight: 36) }
                .buttonStyle(.action(radius: 16, fills: true))
                .disabled(creating || chosen.isEmpty || name.allSatisfy(\.isWhitespace))
                .accessibilityIdentifier("confirmCreateGroup")
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, isEmbedded ? 16 : 0)
                .homeBarClearance(!isEmbedded)
                .background(palette.background.color, ignoresSafeAreaEdges: .bottom)
        }
        .task { pictures = await model.contactPictures() }
    }

    private func create() {
        guard !creating else { return }
        creating = true
        let name = name, members = model.snapshot.chats.map(\.id).filter(chosen.contains)
        Task {
            let id = await model.perform { try await $0.createGroup(named: name, inviting: members) }
            creating = false
            if let id { model.show(.group(id)) }
        }
    }
}

struct CreateStadiumScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @State private var name = ""
    @State private var creating = false
    let isEmbedded: Bool

    var body: some View {
        CreationPage(title: strings(.createStadiumAction), isEmbedded: isEmbedded) {
            OutlinedField(title: strings(.stadiumNameLabel), text: $name, identifier: "stadiumName", icon: .podcasts, capitalization: .sentences)
            Text(strings(.createStadiumHint))
                .typography(.labelMedium)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .fixedSize(horizontal: false, vertical: true)
            Button(strings(.createStadiumAction), action: create)
                .buttonStyle(.action(radius: 16, fills: true))
                .disabled(creating || name.allSatisfy(\.isWhitespace))
                .accessibilityIdentifier("confirmCreateStadium")
        }
    }

    private func create() {
        guard !creating else { return }
        creating = true
        let name = name
        Task {
            let id = await model.perform { try await $0.createStadium(named: name) }
            creating = false
            if let id { model.show(.stadium(id)) }
        }
    }
}

struct JoinStadiumScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @State private var code = ""
    @State private var status: String?
    @State private var joining: String?
    @State private var isVisible = false
    let isEmbedded: Bool

    var body: some View {
        CreationPage(title: strings(.joinStadiumAction), isEmbedded: isEmbedded) {
            Text(strings(.joinStadiumHint))
                .typography(.bodySmall)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .fixedSize(horizontal: false, vertical: true)
            OutlinedField(
                title: strings(.stadiumInviteLabel), text: $code, identifier: "stadiumInvite", height: 120, isMultiline: true
            ) {
                PasteButton(payloadType: String.self) { values in
                    let pasted = values.first ?? ""
                    Task { @MainActor in if !pasted.isEmpty { code = pasted } }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.circle)
                .tint(palette.primary.color)
                .padding(.top, 8)
            }
            Button(strings(.joinStadiumAction), action: join)
                .buttonStyle(.action(.tonal, radius: 16, fills: true))
                .disabled(code.allSatisfy(\.isWhitespace))
                .accessibilityIdentifier("confirmJoinStadium")
            if let status {
                Text(status)
                    .typography(.labelMedium)
                    .foregroundStyle(palette.primary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("notice")
            }
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
    }

    private func join() {
        let entered = code.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            switch await model.room({ try await $0.joinStadium(entered) }) {
            case .success(let join): await wait(for: join)
            case .failure(.alreadyJoined(let id)): model.show(.stadium(id))
            case .failure(let failure): status = text(for: failure)
            case nil: break
            }
        }
    }

    private func wait(for join: PendingJoin) async {
        code = ""
        joining = join.id
        status = strings(.stadiumJoinDialing, join.name)
        let joined = await model.waitForStadium(join)
        guard joining == join.id else { return }
        joining = nil
        status = joined ? strings(.stadiumJoined, join.name) : strings(.connectionTimeout)
        if joined, isVisible { model.show(.stadium(join.id)) }
    }

    private func text(for failure: RoomFailure) -> String {
        switch failure {
        case .invalidInvitation(let reason): strings.invitationError(reason)
        case .ownInvitation: strings(.selfInviteError)
        case .noAddress: strings(.inviteAcceptedNoAddr)
        default: strings(.notAStadiumInvite)
        }
    }
}

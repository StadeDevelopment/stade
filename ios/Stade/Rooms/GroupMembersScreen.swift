import StadeKit
import StadeUI
import SwiftUI

struct GroupMembersScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @State private var detail: GroupDetail?
    @State private var pictures = [String: Data]()
    @State private var removing: GroupMember?
    @State private var confirms = false
    @State private var notice: ChatNotice?
    let groupID: String

    var body: some View {
        VStack(spacing: 0) {
            TopBar(strings(.groupMembersTitle), tone: palette.surface) { model.back() }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(detail?.members ?? []) { member in row(member) }
                }
            }
            .chatNotice($notice)
        }
        .background(palette.surfaceContainerLow.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(strings(.groupMembersTitle))
        .confirmation(
            strings(.kickMemberTitle, removing?.name ?? ""), message: strings(.kickMemberBody), icon: .personRemove,
            isPresented: $confirms, confirm: strings(.kickMemberAction), cancel: strings(.cancel)
        ) { if let removing { remove(removing) } }
        .task(id: model.revision) { await reload() }
        .closes(room: groupID, exists: model.group(groupID) != nil)
    }

    @ViewBuilder private func row(_ member: GroupMember) -> some View {
        let opens = member.isContact && !member.isSelf
        HStack(spacing: 0) {
            Button { model.open(.profile(member.id)) } label: {
                HStack(spacing: 12) {
                    Avatar(name: member.name, key: member.signingKey, size: 44, picture: model.picture(of: member, in: pictures))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(member.isSelf ? "\(member.name) (\(strings(.youLabel)))" : member.name).typography(.bodyLarge, weight: .medium)
                        if member.isCreator {
                            Text(strings(.groupAdminBadge)).typography(.labelSmall).foregroundStyle(palette.primary.color)
                        }
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(StadePressStyle())
            .allowsHitTesting(opens)
            .accessibilityElement(children: .combine)
            .accessibilityRemoveTraits(opens ? [] : .isButton)
            .accessibilityIdentifier("member")
            if detail?.isCreator == true, !member.isSelf {
                ChatIconButton(icon: .personRemove, title: strings(.kickMemberAction), size: 24) {
                    removing = member
                    confirms = true
                }
                .foregroundStyle(palette.error.color)
                .accessibilityIdentifier("removeMember")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func reload() async {
        detail = await model.perform { try await $0.group(groupID) } ?? nil
        pictures = await model.contactPictures()
    }

    private func remove(_ member: GroupMember) {
        Task {
            if case .success = await model.room({ try await $0.removeMember(member.id, fromGroup: groupID) }) {
                notice = ChatNotice(text: strings(.memberKicked, member.name), kind: .info)
            } else {
                notice = ChatNotice(text: strings(.kickMemberFailed), kind: .info)
            }
            await reload()
        }
    }
}

private struct ClosesWithRoom: ViewModifier {
    @Environment(AppModel.self) private var model
    let id: String
    let exists: Bool

    func body(content: Content) -> some View {
        content.onChange(of: exists) { _, exists in if !exists, model.isUnlocked { model.close(room: id) } }
    }
}

extension View {
    func closes(room id: String, exists: Bool) -> some View { modifier(ClosesWithRoom(id: id, exists: exists)) }
}

import StadeKit
import StadeUI
import SwiftUI

extension Avatar {
    init(group name: String, size: CGFloat) { self.init(name: name, key: Data(), size: size, icon: .group) }

    init(stadium: StadiumSummary, size: CGFloat) {
        self.init(name: stadium.name, key: Data(), size: size, icon: .podcasts, isOfficial: stadium.isOfficial)
    }

    init(room: RoomSummary, size: CGFloat) {
        switch room {
        case .group(let group): self.init(group: group.name, size: size)
        case .stadium(let stadium): self.init(stadium: stadium, size: size)
        }
    }
}

struct CreationScreen: View {
    let creation: HomeCreation
    var isEmbedded = false

    var body: some View {
        switch creation {
        case .contact: AddContactScreen(isEmbedded: isEmbedded)
        case .group: CreateGroupScreen(isEmbedded: isEmbedded)
        case .stadium: CreateStadiumScreen(isEmbedded: isEmbedded)
        case .joinStadium: JoinStadiumScreen(isEmbedded: isEmbedded)
        }
    }
}

struct CreationPage<Content: View>: View {
    @Environment(\.stadePalette) private var palette
    let title: String
    let isEmbedded: Bool
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            if isEmbedded {
                TopBar(tone: palette.surfaceContainerHighest) { BarTitle(text: title, style: .titleMedium) } actions: { EmptyView() }
            } else {
                HStack {
                    IdentityHeader()
                    Spacer()
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 64)
                .background(palette.surfaceContainerHighest.color, ignoresSafeAreaEdges: .top)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { content }
                    .padding(16)
                    .padding(.bottom, isEmbedded ? 0 : HomeActionBar.clearance)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(title)
    }
}

struct ContactChoice: View {
    @Environment(\.stadePalette) private var palette
    let chat: ChatSummary
    let picture: Data?
    let size: CGFloat
    @Binding var chosen: Set<String>

    var body: some View {
        let isChosen = chosen.contains(chat.id), isLarge = size > 40
        Button {
            if isChosen { chosen.remove(chat.id) } else { chosen.insert(chat.id) }
        } label: {
            HStack(spacing: isLarge ? 14 : 12) {
                Avatar(name: chat.nickname, key: chat.signingKey, size: size, picture: picture)
                    .overlay(alignment: .bottomTrailing) {
                        if isChosen {
                            Icon(.check, size: isLarge ? 11 : 10)
                                .foregroundStyle(palette.onPrimary.color)
                                .frame(width: isLarge ? 14 : 12, height: isLarge ? 14 : 12)
                                .background(palette.primary.color, in: Circle())
                                .padding(2)
                                .background(palette.surface.color, in: Circle())
                        }
                    }
                Text(chat.nickname).typography(.bodyLarge, weight: isLarge ? .medium : nil).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, isLarge ? 12 : 8)
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(StadePressStyle())
        .accessibilityLabel(chat.nickname)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityIdentifier("contactChoice")
    }
}

struct ContactPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @State private var chosen = Set<String>()
    @State private var pictures = [String: Data]()
    @State private var height: CGFloat = 0
    let title: String
    var hint: String?
    let action: String
    let excluded: Set<String>
    let onCancel: () -> Void
    let onChoose: ([String]) -> Void

    var body: some View {
        let contacts = model.snapshot.chats.filter { !excluded.contains($0.id) }
        MessageDialog(icon: .personAdd, title: title) {
            if contacts.isEmpty {
                Text(strings(.noContactsToAdd)).accessibilityIdentifier("noContactsToAdd")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if let hint { Text(hint).typography(.labelMedium) }
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(contacts) { ContactChoice(chat: $0, picture: pictures[$0.id], size: 36, chosen: $chosen) }
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: min(max(height, 52), 320))
                    .foregroundStyle(palette.onBackground.color)
                }
            }
        } actions: {
            Button(strings(.cancel), action: onCancel).buttonStyle(.action(.text)).accessibilityIdentifier("dialogCancel")
            Button(action) { onChoose(contacts.map(\.id).filter(chosen.contains)) }
                .buttonStyle(.action(.text))
                .disabled(chosen.isEmpty)
                .accessibilityIdentifier("dialogConfirm")
        }
        .task { pictures = await model.contactPictures() }
    }
}

extension AppStrings {
    func invitationError(_ failure: InvitationFailure) -> String {
        switch failure {
        case .missingPrefix(let start): self(.inviteMissingPrefix, start)
        case .stadeIDInstead: self(.inviteCodeIsStadeId)
        case .tooShort(let expected, let actual): self(.inviteTooShort, actual, expected)
        case .badMagic: self(.inviteBadMagic)
        case .badVersion(let version): self(.inviteBadVersion, version)
        case .badNickname(let length): self(.inviteBadNickname, length)
        case .badAddresses(let length): self(.inviteBadAddressBlob, length)
        case .classicalSignature: self(.inviteEdVerifyFail)
        case .postQuantumSignature: self(.inviteMlDsaVerifyFail)
        case .trailingBytes(let extra): self(.inviteTrailingBytes, extra)
        }
    }
}

import PhotosUI
import StadeKit
import StadeUI
import SwiftUI

extension ProfileStatus {
    var title: ChatTextKey {
        switch self {
        case .none: .profileStatusNone
        case .online: .online
        case .idle: .profileStatusIdle
        case .dnd: .profileStatusDnd
        case .offline: .offline
        }
    }

    func color(_ palette: StadePalette) -> Color {
        switch self {
        case .none: palette.onSurfaceVariant.color.opacity(0.35)
        case .online: palette.online
        case .idle: TonePair(0xe2a33c, 0xe2a33c).color
        case .dnd: palette.error.color
        case .offline: palette.offline
        }
    }
}

struct ProfileStatusPill: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    let status: ProfileStatus

    var body: some View {
        if status == .none {
            Text(strings(status.title)).typography(.labelMedium).foregroundStyle(palette.onSurfaceVariant.color)
        } else {
            HStack(spacing: 7) {
                Circle().frame(width: 8, height: 8)
                Text(strings(status.title)).typography(.labelMedium)
            }
            .foregroundStyle(status.color(palette))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(status.color(palette).opacity(0.16), in: Capsule())
        }
    }
}

struct ProfileStatusDot: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    let status: ProfileStatus
    var size: CGFloat = 13
    var ring: TonePair?

    var body: some View {
        if status != .none {
            Circle().fill(status.color(palette))
                .padding(2)
                .background((ring ?? palette.surfaceContainerHighest).color, in: Circle())
                .frame(width: size, height: size)
                .accessibilityElement()
                .accessibilityLabel(strings(status.title))
        }
    }
}

struct MyProfilePanel: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    private static let dismissalDrag: CGFloat = 56

    @State private var status: ProfileStatus
    @State private var bio: String
    @State private var isSaved = false
    @State private var picksAvatar = false
    @State private var confirmsRemoval = false
    @State private var picked: PhotosPickerItem?
    @State private var editing: EditedPicture?
    @State private var height: CGFloat?
    let nickname: String
    let preferences: ChatPreferences
    let signingKey: Data
    let onSave: (ProfileStatus, String) async -> Void
    let onAvatar: (Data?) async -> Void
    let onClose: () -> Void

    private struct EditedPicture: Identifiable {
        let id = UUID()
        let contents: Data
    }

    init(
        nickname: String, signingKey: Data, preferences: ChatPreferences, onSave: @escaping (ProfileStatus, String) async -> Void,
        onAvatar: @escaping (Data?) async -> Void, onClose: @escaping () -> Void
    ) {
        self.nickname = nickname
        self.preferences = preferences
        self.onSave = onSave
        self.onAvatar = onAvatar
        self.onClose = onClose
        self.signingKey = signingKey
        _status = State(initialValue: ProfileStatus(rawValue: preferences.status) ?? .none)
        _bio = State(initialValue: preferences.bio)
    }

    private var isChanged: Bool { bio != preferences.bio || status.rawValue != preferences.status }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(strings(.myProfileTitle)).typography(.titleMedium).frame(maxWidth: .infinity, alignment: .leading)
                    ChatIconButton(icon: .close, title: strings(.closeAction), action: onClose)
                }
                HStack(spacing: 16) {
                    avatar
                    VStack(alignment: .leading, spacing: 4) {
                        Text(nickname).typography(.titleLarge).lineLimit(1)
                        ProfileStatusPill(status: status)
                    }
                }
                .padding(.bottom, 10)
                heading(.profileStatusSection)
                tiles
                note(.profileStatusManualNote).padding(.bottom, 10)
                heading(.profileAboutSection)
                TextField("", text: $bio, prompt: Text(strings(.profileAboutPlaceholder)), axis: .vertical)
                    .typography(.bodyMedium)
                    .lineLimit(2...4)
                    .padding(12)
                    .overlay { RoundedRectangle(cornerRadius: StadeRadius.medium).stroke(palette.outline.color) }
                    .onChange(of: bio) { bio = Self.cleaned(bio) }
                    .accessibilityIdentifier("profileAbout")
                Text(verbatim: "\(bio.utf16.count)/\(ChatProfile.maximumBioLength)").typography(.labelMedium).foregroundStyle(palette.onSurfaceVariant.color)
                note(.profileSharedNote)
                Button(action: save) {
                    Text(strings(isSaved && !isChanged ? .profileSaved : .saveAction)).frame(maxWidth: .infinity)
                }
                .buttonStyle(.action(.filled, fills: true))
                .disabled(!isChanged)
                .padding(.top, 6)
                .accessibilityIdentifier("saveProfile")
                Capsule().fill(palette.onSurfaceVariant.color.opacity(0.4)).frame(width: 44, height: 4)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .contentShape(Rectangle())
                    .gesture(DragGesture().onEnded { if $0.translation.height < -Self.dismissalDrag { onClose() } })
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: 520, maxHeight: height)
        .background(palette.surfaceContainerHigh.color)
        .foregroundStyle(palette.onBackground.color)
        .photosPicker(isPresented: $picksAvatar, selection: $picked, matching: .images)
        .task(id: picked) {
            guard let picked else { return }
            if let contents = try? await picked.loadTransferable(type: Data.self) { editing = EditedPicture(contents: contents) }
            self.picked = nil
        }
        .fullScreenCover(item: $editing) { picture in
            if let editor = PictureEditor(contents: picture.contents, isCircular: true, onSave: { contents in
                editing = nil
                Task { await onAvatar(contents) }
            }, onCancel: { editing = nil }) {
                editor
            } else {
                Color.clear.onAppear { editing = nil }
            }
        }
        .confirmation(
            strings(.removeAvatarConfirmTitle), message: strings(.removeAvatarConfirmBody), icon: .delete, isPresented: $confirmsRemoval,
            confirm: strings(.removeAvatarAction), cancel: strings(.cancel)
        ) { Task { await onAvatar(nil) } }
    }

    @ViewBuilder private var avatar: some View {
        let label = Avatar(name: nickname, key: signingKey, size: 76, picture: preferences.avatar).overlay(alignment: .bottomTrailing) {
            Icon(.photoCamera, size: 12).foregroundStyle(palette.onPrimary.color)
                .frame(width: 26, height: 26).background(palette.primary.color, in: Circle())
        }
        Group {
            if preferences.avatar == nil {
                Button { picksAvatar = true } label: { label }
            } else {
                Menu {
                    Button { picksAvatar = true } label: { Label { Text(strings(.changeAvatarAction)) } icon: { Icon(.photoCamera, size: 20) } }
                    Button(role: .destructive) { confirmsRemoval = true } label: { Label { Text(strings(.removeAvatarAction)) } icon: { Icon(.delete, size: 20) } }
                } label: { label }
            }
        }
        .buttonStyle(StadePressStyle())
        .accessibilityLabel(strings(.changeAvatarAction))
        .accessibilityIdentifier("changeAvatar")
    }

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
            ForEach(ProfileStatus.allCases, id: \.self) { option in
                Button { status = option } label: {
                    HStack(spacing: 10) {
                        Circle().fill(option.color(palette)).frame(width: 10, height: 10)
                        Text(strings(option.title)).typography(.bodyMedium).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 12)
                    .background(
                        option == status ? palette.primary.color.opacity(0.16) : palette.surfaceContainerHighest.color,
                        in: RoundedRectangle(cornerRadius: StadeRadius.medium)
                    )
                }
                .buttonStyle(StadePressStyle())
                .accessibilityAddTraits(option == status ? .isSelected : [])
            }
        }
    }

    private func heading(_ key: ChatTextKey) -> some View {
        Text(strings(key)).typography(.titleSmall).foregroundStyle(palette.onSurfaceVariant.color)
    }

    private func note(_ key: ChatTextKey) -> some View {
        Text(strings(key)).typography(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color)
    }

    private static func cleaned(_ text: String) -> String {
        let line = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        guard line.utf16.count > ChatProfile.maximumBioLength else { return line }
        var kept = line
        while kept.utf16.count > ChatProfile.maximumBioLength { kept.removeLast() }
        return kept
    }

    private func save() {
        bio = bio.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            await onSave(status, bio)
            isSaved = true
            try? await Task.sleep(for: .milliseconds(1400))
            isSaved = false
        }
    }
}

extension EnvironmentValues {
    @Entry var showsMyProfile: Binding<Bool>?
}

struct MyProfileHost: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOpen = false

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(isOpen)
            .environment(\.showsMyProfile, Binding { isOpen } set: { slide($0) })
            .overlay {
                if isOpen {
                    Color.black.opacity(0.45)
                        .ignoresSafeArea()
                        .onTapGesture { slide(false) }
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .top) {
                if isOpen, let identity = model.snapshot.identity {
                    MyProfilePanel(
                        nickname: identity.nickname, signingKey: identity.signingKey, preferences: model.profile,
                        onSave: { await model.setProfile(status: $0, bio: $1) }, onAvatar: { await model.setAvatar($0) },
                        onClose: { slide(false) }
                    )
                    .background(alignment: .bottom) { palette.surfaceContainerHigh.color.ignoresSafeArea(edges: .top) }
                    .clipShape(PanelShape())
                    .shadow(radius: 10)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { slide(false) }
                    .accessibilityIdentifier("myProfile")
                }
            }
    }

    private func slide(_ isShown: Bool) {
        withAnimation(isShown ? .spring(duration: 0.4, bounce: 0.18) : .easeInOut(duration: 0.32)) { isOpen = isShown }
    }
}

private struct PanelShape: Shape {
    private static let radius: CGFloat = 32

    func path(in area: CGRect) -> Path {
        let extended = CGRect(x: area.minX, y: area.minY - 200, width: area.width, height: area.height + 200)
        return Path(roundedRect: extended, cornerRadii: RectangleCornerRadii(bottomLeading: Self.radius, bottomTrailing: Self.radius))
    }
}

struct MyAvatar: View {
    @Environment(AppModel.self) private var model
    let identity: IdentitySummary
    var ring: TonePair?

    var body: some View {
        Avatar(name: identity.nickname, key: identity.signingKey, size: 38, picture: model.profile.avatar)
            .overlay(alignment: .bottomTrailing) {
                ProfileStatusDot(status: ProfileStatus(rawValue: model.profile.status) ?? .none, ring: ring)
            }
    }
}

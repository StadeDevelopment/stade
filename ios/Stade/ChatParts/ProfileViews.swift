import PhotosUI
import StadeKit
import StadeUI
import SwiftUI

extension ProfileStatus {
    var title: ChatKey {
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
        case .online: TonePair(0x22c55e, 0x22c55e).color
        case .idle: TonePair(0xe2a33c, 0xe2a33c).color
        case .dnd: palette.error.color
        case .offline: TonePair(0x98a2b3, 0x98a2b3).color
        }
    }
}

struct ProfileStatusPill: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    let status: ProfileStatus

    var body: some View {
        if status == .none {
            Text(strings(status.title)).font(StadeFont.label).foregroundStyle(palette.onSurfaceVariant.color)
        } else {
            HStack(spacing: 7) {
                Circle().frame(width: 8, height: 8)
                Text(strings(status.title)).font(StadeFont.label)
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

    var body: some View {
        if status != .none {
            Circle().fill(status.color(palette))
                .padding(2)
                .background(palette.surfaceContainerHighest.color, in: Circle())
                .frame(width: size, height: size)
                .accessibilityElement()
                .accessibilityLabel(strings(status.title))
        }
    }
}

struct MyProfilePanel<Portrait: View>: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    @State private var status: ProfileStatus
    @State private var bio: String
    @State private var isSaved = false
    @State private var picksAvatar = false
    @State private var confirmsRemoval = false
    @State private var picked: PhotosPickerItem?
    @State private var editing: EditedPicture?
    let nickname: String
    let preferences: ChatPreferences
    let portrait: Portrait
    let onSave: (ProfileStatus, String) async -> Void
    let onAvatar: (Data?) async -> Void
    let onClose: () -> Void

    private struct EditedPicture: Identifiable {
        let id = UUID()
        let contents: Data
    }

    init(
        nickname: String, preferences: ChatPreferences, onSave: @escaping (ProfileStatus, String) async -> Void,
        onAvatar: @escaping (Data?) async -> Void, onClose: @escaping () -> Void, @ViewBuilder portrait: () -> Portrait
    ) {
        self.nickname = nickname
        self.preferences = preferences
        self.onSave = onSave
        self.onAvatar = onAvatar
        self.onClose = onClose
        self.portrait = portrait()
        _status = State(initialValue: ProfileStatus(rawValue: preferences.status) ?? .none)
        _bio = State(initialValue: preferences.bio)
    }

    private var isChanged: Bool { bio != preferences.bio || status.rawValue != preferences.status }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(strings(.myProfileTitle)).font(StadeFont.titleMedium).frame(maxWidth: .infinity, alignment: .leading)
                    ChatIconButton(symbol: "xmark", title: strings(.closeAction), action: onClose)
                }
                HStack(spacing: 16) {
                    avatar
                    VStack(alignment: .leading, spacing: 4) {
                        Text(nickname).font(StadeFont.titleLarge).lineLimit(1)
                        ProfileStatusPill(status: status)
                    }
                }
                .padding(.bottom, 10)
                heading(.profileStatusSection)
                tiles
                note(.profileStatusManualNote).padding(.bottom, 10)
                heading(.profileAboutSection)
                TextField("", text: $bio, prompt: Text(strings(.profileAboutPlaceholder)), axis: .vertical)
                    .font(StadeFont.body)
                    .lineLimit(2...4)
                    .padding(12)
                    .overlay { RoundedRectangle(cornerRadius: StadeRadius.medium).stroke(palette.outline.color) }
                    .onChange(of: bio) { bio = Self.cleaned(bio) }
                    .accessibilityIdentifier("profileAbout")
                Text(verbatim: "\(bio.utf16.count)/\(ChatProfile.maximumBioLength)").font(StadeFont.label).foregroundStyle(palette.onSurfaceVariant.color)
                note(.profileSharedNote)
                Button(action: save) {
                    Text(strings(isSaved && !isChanged ? .profileSaved : .saveAction)).frame(maxWidth: .infinity)
                }
                .buttonStyle(StadeFilledButtonStyle())
                .disabled(!isChanged)
                .padding(.top, 6)
                .accessibilityIdentifier("saveProfile")
            }
            .padding(20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: 520)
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
        .alert(strings(.removeAvatarConfirmTitle), isPresented: $confirmsRemoval) {
            Button(strings(.removeAvatarAction), role: .destructive) { Task { await onAvatar(nil) } }
            Button(strings(.cancel), role: .cancel) {}
        } message: { Text(strings(.removeAvatarConfirmBody)) }
    }

    @ViewBuilder private var avatar: some View {
        let label = portrait.frame(width: 76, height: 76).clipShape(Circle()).overlay(alignment: .bottomTrailing) {
            Image(systemName: "camera.fill").font(.system(size: 12)).foregroundStyle(palette.onPrimary.color)
                .frame(width: 26, height: 26).background(palette.primary.color, in: Circle())
        }
        Group {
            if preferences.avatar == nil {
                Button { picksAvatar = true } label: { label }
            } else {
                Menu {
                    Button { picksAvatar = true } label: { Label(strings(.changeAvatarAction), systemImage: "camera") }
                    Button(role: .destructive) { confirmsRemoval = true } label: { Label(strings(.removeAvatarAction), systemImage: "trash") }
                } label: { label }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings(.changeAvatarAction))
        .accessibilityIdentifier("changeAvatar")
    }

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
            ForEach(ProfileStatus.allCases, id: \.self) { option in
                Button { status = option } label: {
                    HStack(spacing: 10) {
                        Circle().fill(option.color(palette)).frame(width: 10, height: 10)
                        Text(strings(option.title)).font(StadeFont.body).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 12)
                    .background(
                        option == status ? palette.primary.color.opacity(0.16) : palette.surfaceContainerHighest.color,
                        in: RoundedRectangle(cornerRadius: StadeRadius.medium)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(option == status ? .isSelected : [])
            }
        }
    }

    private func heading(_ key: ChatKey) -> some View {
        Text(strings(key)).font(StadeFont.titleSmall).foregroundStyle(palette.onSurfaceVariant.color)
    }

    private func note(_ key: ChatKey) -> some View {
        Text(strings(key)).font(StadeFont.bodySmall).foregroundStyle(palette.onSurfaceVariant.color)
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

import StadeKit
import StadeUI
import SwiftUI

struct SettingsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var exports = false
    @State private var confirmsLogout = false
    @State private var checksBackup = false
    @State private var activatesStadey = false

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model.strings(.settingsTitle), tone: palette.primaryContainer) { model.back() }
            ScrollView {
                VStack(spacing: 0) {
                    if let identity = model.snapshot.identity { ProfileHeader(identity: identity) }
                    VStack(alignment: .leading, spacing: 0) { sections }.padding(.horizontal, 16)
                }
                .padding(.bottom, 32)
            }
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(model.strings(.settingsTitle))
        .dialog(isPresented: $exports, dismissable: false) { BackupDialog { exports = false } }
        .dialog(isPresented: $checksBackup, dismissable: false) { BackupCheckDialog { checksBackup = false } }
        .stadeyVisibility($activatesStadey, purpose: .activate)
        .confirmation(
            model.strings(.logout), message: model.strings(.logoutBody), icon: .logout,
            isPresented: $confirmsLogout, confirm: model.strings(.logoutConfirm), cancel: model.strings(.cancel)
        ) { Task { await model.wipe() } }
    }

    @ViewBuilder private var sections: some View {
        SectionLabel(model.strings(.settingsAppearance))
        let showsStadey = model.snapshot.settings.platform.stadeyVisible
        VStack(spacing: 2) {
            link(
                .settingsTheme, model.strings(model.theme.title), .palette, .theme, "settingsTheme", tint: palette.tertiary.color,
                position: showsStadey ? .single : .top
            )
            if !showsStadey {
                RowButton(
                    title: model.strings(.activateStadeyTitle), subtitle: model.strings(.activateStadeySubtitle), icon: .smartToy,
                    tint: palette.primary.color, position: .bottom, identifier: "activateStadey"
                ) { activatesStadey = true } trailing: { EmptyView() }
            }
        }
        SectionLabel(model.strings(.languageSection))
        link(.settingsLanguage, model.language.displayName, .translate, .language, "settingsLanguage")
        NotificationSettingsSection(
            isEnabled: model.setting(\.notificationsEnabled), hidesContent: model.setting(\.notificationsHideContent)
        )
        SectionLabel(model.strings(.networkSection))
        link(.transportsTitle, model.strings(.transportsSubtitle), .settingsEthernet, .transports, "transportsTitle")
        SectionLabel(model.strings(.settingsSecurity))
        link(.securityTitle, model.strings(.securitySubtitle), .lock, .security, "securityTitle")
        SectionLabel(model.strings(.settingsAbout))
        link(.settingsAbout, model.strings(.aboutSubtitle), .info, .about, "settingsAbout")
        SectionLabel(model.strings(.starredMessagesTitle))
        link(.starredMessagesTitle, model.strings(.starredMessagesSubtitle), .star, .starred, "starredMessagesTitle")
        SectionLabel(model.strings(.archiveSettingsTitle))
        link(.archiveSettingsTitle, model.strings(.keepChatsArchivedTitle), .archive, .archiveSettings, "archiveSettingsTitle")
        SectionLabel(model.strings(.backupSection))
        VStack(spacing: 2) {
            RowButton(
                title: model.strings(.backupTitle), subtitle: model.strings(.backupSubtitle),
                icon: .save, tint: palette.primary.color, position: .top, identifier: "backup"
            ) { exports = true } trailing: { EmptyView() }
            RowButton(
                title: model.strings(.backupVerifyTitle), subtitle: model.strings(.backupVerifySubtitle),
                icon: .factCheck, tint: palette.primary.color, position: .bottom, identifier: "checkBackup"
            ) { checksBackup = true } trailing: { EmptyView() }
        }
        SectionLabel(model.strings(.accountSection))
        RowButton(
            title: model.strings(.logout), subtitle: model.strings(.logoutSubtitle),
            icon: .logout, destructive: true, identifier: "wipe"
        ) { confirmsLogout = true } trailing: { EmptyView() }
    }

    private func link(
        _ title: TextKey, _ subtitle: String, _ icon: StadeIcon, _ route: Route, _ identifier: String, tint: Color? = nil,
        position: GroupPosition = .single
    ) -> some View {
        RowButton(
            title: model.strings(title), subtitle: subtitle, icon: icon,
            tint: tint ?? palette.primary.color, position: position, identifier: identifier
        ) { model.open(route) } trailing: { Chevron() }
    }
}

private struct ProfileHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.showsMyProfile) private var showsMyProfile
    @State private var copied = false
    let identity: IdentitySummary

    var body: some View {
        let tone = palette.onPrimaryContainer.color
        VStack(spacing: 0) {
            Button { showsMyProfile?.wrappedValue = true } label: {
                Avatar(name: identity.nickname, key: identity.signingKey, size: 84, picture: model.profile.avatar)
                    .overlay(alignment: .bottomTrailing) {
                        if showsMyProfile != nil {
                            Icon(.edit, size: 16)
                                .foregroundStyle(palette.onPrimary.color)
                                .frame(width: 28, height: 28)
                                .background(palette.primary.color, in: Circle())
                        }
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(StadePressStyle())
            .disabled(showsMyProfile == nil)
            .accessibilityLabel(model.strings(.profileOpenAction))
            .accessibilityIdentifier("settingsProfile")
            .padding(.bottom, 14)
            Text(identity.nickname).typography(.headlineSmall).multilineTextAlignment(.center)
            Group {
                if let status = ProfileStatus(rawValue: model.profile.status), status != .none { ProfileStatusPill(status: status) } else {
                    Text(model.strings(.localIdentity)).typography(.bodySmall).foregroundStyle(tone.opacity(0.65))
                }
            }
            .padding(.top, 6)
            if !model.profile.bio.allSatisfy(\.isWhitespace) {
                Text(model.profile.bio).typography(.bodyMedium).foregroundStyle(tone.opacity(0.85)).multilineTextAlignment(.center).padding(.top, 8)
            }
            Button(action: copy) {
                HStack(spacing: 10) {
                    Icon(copied ? .check : .fingerprint, size: 18).opacity(copied ? 1 : 0.7)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.strings(copied ? .fingerprintCopied : .fingerprint)).typography(.labelSmall).opacity(0.65)
                        Text(identity.fingerprint).typography(.bodySmall, design: .monospaced).multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Icon(.contentCopy, size: 16).opacity(0.5)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(palette.primary.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                .contentShape(Rectangle())
            }
            .buttonStyle(StadePressStyle())
            .padding(.top, 16)
            .accessibilityIdentifier("copyFingerprint")
        }
        .foregroundStyle(tone)
        .padding(.top, 20)
        .padding(.horizontal, 24)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity)
        .background(palette.primaryContainer.color)
        .task(id: copied) {
            guard copied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            withAnimation { copied = false }
        }
    }

    private func copy() {
        model.copy(identity.fingerprint)
        withAnimation { copied = true }
    }
}

extension AppTheme {
    var title: TextKey {
        switch self {
        case .system: .themeSystem
        case .light: .themeLight
        case .dark: .themeDark
        }
    }
}

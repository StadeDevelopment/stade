import StadeKit
import StadeUI
import SwiftUI

struct SettingsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var exports = false
    @State private var confirmsLogout = false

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
        .confirmation(
            model.strings(.logout), message: model.strings(.logoutBody), symbol: "rectangle.portrait.and.arrow.right",
            isPresented: $confirmsLogout, confirm: model.strings(.logoutConfirm), cancel: model.strings(.cancel)
        ) { Task { await model.wipe() } }
    }

    @ViewBuilder private var sections: some View {
        SectionLabel(model.strings(.settingsAppearance))
        link(.settingsTheme, model.strings(model.theme.title), "paintpalette.fill", .theme)
        SectionLabel(model.strings(.languageSection))
        link(.settingsLanguage, model.language.displayName, "translate", .language)
        SectionLabel(model.strings(.networkSection))
        link(.transportsTitle, model.strings(.transportsSubtitle), "point.3.connected.trianglepath.dotted", .transports)
        SectionLabel(model.strings(.settingsSecurity))
        link(.securityTitle, model.strings(.securitySubtitle), "lock.fill", .security)
        SectionLabel(model.strings(.settingsAbout))
        link(.settingsAbout, model.strings(.aboutSubtitle), "info.circle.fill", .about)
        SectionLabel(model.strings(.backupSection))
        RowButton(
            title: model.strings(.backupTitle), subtitle: model.strings(.backupSubtitle),
            systemImage: "square.and.arrow.down.fill", tint: palette.primary.color, identifier: "backup"
        ) { exports = true } trailing: { EmptyView() }
        SectionLabel(model.strings(.accountSection))
        RowButton(
            title: model.strings(.logout), subtitle: model.strings(.logoutSubtitle),
            systemImage: "rectangle.portrait.and.arrow.right", destructive: true, identifier: "wipe"
        ) { confirmsLogout = true } trailing: { EmptyView() }
    }

    private func link(_ title: TextKey, _ subtitle: String, _ symbol: String, _ route: Route) -> some View {
        RowButton(
            title: model.strings(title), subtitle: subtitle, systemImage: symbol, tint: palette.primary.color, identifier: title.rawValue
        ) { model.open(route) } trailing: { Chevron() }
    }
}

private struct ProfileHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var copied = false
    let identity: IdentitySummary

    var body: some View {
        let tone = palette.onPrimaryContainer.color
        VStack(spacing: 0) {
            Avatar(name: identity.nickname, key: identity.signingKey, size: 84).padding(.bottom, 14)
            Text(identity.nickname).typography(.headlineSmall).multilineTextAlignment(.center)
            Text(model.strings(.localIdentity)).typography(.bodySmall).foregroundStyle(tone.opacity(0.65)).padding(.top, 6)
            Button(action: copy) {
                HStack(spacing: 10) {
                    Image(systemName: copied ? "checkmark" : "touchid").icon(18).opacity(copied ? 1 : 0.7)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.strings(copied ? .fingerprintCopied : .fingerprint)).typography(.labelSmall).opacity(0.65)
                        Text(identity.fingerprint).typography(.bodySmall, design: .monospaced).multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "doc.on.doc").icon(16).opacity(0.5)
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
        .background(palette.primaryContainer.color, in: UnevenRoundedRectangle(bottomLeadingRadius: 28, bottomTrailingRadius: 28))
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

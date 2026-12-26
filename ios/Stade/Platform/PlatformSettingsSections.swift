import StadeKit
import StadeUI
import SwiftUI

struct NotificationSettingsSection: View {
    @Environment(\.appStrings) private var strings
    @Environment(\.stadePalette) private var palette
    @Environment(\.openURL) private var openURL
    @Binding var isEnabled: Bool
    @Binding var hidesContent: Bool

    var body: some View {
        SectionLabel(strings(.notificationsSection))
        VStack(spacing: 2) {
            ToggleRow(
                title: strings(.messageNotificationsTitle), subtitle: strings(isEnabled ? .notificationsOnSubtitle : .notificationsOffSubtitle),
                icon: isEnabled ? .notifications : .notificationsOff, tint: isEnabled ? palette.primary.color : palette.onSurfaceVariant.color,
                isOn: $isEnabled, position: .top, identifier: "notificationsEnabled"
            )
            if isEnabled {
                ToggleRow(
                    title: strings(.hideNotificationTitle),
                    subtitle: strings(hidesContent ? .hiddenNotificationSubtitle : .visibleNotificationSubtitle),
                    icon: .visibilityOff, tint: palette.primary.color, isOn: $hidesContent, position: .middle, identifier: "notificationsHideContent"
                )
            }
            RowButton(
                title: strings(.systemNotificationsTitle), subtitle: strings(.systemNotificationsSubtitle), icon: .openInNew,
                tint: palette.primary.color, position: .bottom, identifier: "systemNotifications"
            ) {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
            } trailing: { Chevron() }
        }
    }
}

struct PrivacySettingsRows: View {
    @Environment(\.appStrings) private var strings
    @Environment(\.stadePalette) private var palette
    @Binding var typingSignal: Bool
    @Binding var transportsLocked: Bool
    @Binding var conversationShortcuts: Bool
    var isLast = true

    var body: some View {
        VStack(spacing: 2) {
            ToggleRow(
                title: strings(.typingSignalSettingTitle), subtitle: strings(.typingSignalSettingSubtitle), icon: .keyboard,
                tint: palette.primary.color, isOn: $typingSignal, position: .top, identifier: "typingSignal"
            )
            ToggleRow(
                title: strings(.transportsLockTitle), subtitle: strings(.transportsLockSubtitle), icon: .lock,
                tint: palette.primary.color, isOn: $transportsLocked, position: .middle, identifier: "transportsLock"
            )
            ToggleRow(
                title: strings(.conversationShortcutsTitle),
                subtitle: strings(conversationShortcuts ? .conversationShortcutsOnSubtitle : .conversationShortcutsOffSubtitle), icon: .touchApp,
                tint: palette.primary.color, isOn: $conversationShortcuts, position: isLast ? .bottom : .middle, identifier: "conversationShortcuts"
            )
        }
    }
}

struct ScrambleKeypadRow: View {
    @Environment(\.appStrings) private var strings
    @Environment(\.stadePalette) private var palette
    @State private var isOn: Bool
    private let preferences: PlatformPreferences
    private let position: GroupPosition

    init(preferences: PlatformPreferences = PlatformPreferences(), position: GroupPosition = .single) {
        self.preferences = preferences
        self.position = position
        _isOn = State(initialValue: preferences.scramblesKeypad)
    }

    var body: some View {
        ToggleRow(
            title: strings(.scrambleKeypadTitle), subtitle: strings(isOn ? .scrambleKeypadOnSubtitle : .scrambleKeypadOffSubtitle), icon: .grid3x3,
            tint: palette.primary.color, isOn: $isOn, position: position, identifier: "scrambleKeypad"
        )
        .onChange(of: isOn) { _, isOn in preferences.scramblesKeypad = isOn }
    }
}

struct LanguagePicker: View {
    @Environment(\.appStrings) private var strings
    @Environment(\.stadePalette) private var palette
    @Binding var locale: AppLocale
    var query = ""
    var isSearching = false

    var body: some View {
        ScrollView {
            VStack(spacing: 2) {
                let matches = AppLocale.matching(query)
                if matches.isEmpty {
                    Text(strings(.languageSearchNoResults))
                        .typography(.bodyMedium)
                        .foregroundStyle(palette.onSurfaceVariant.color)
                        .multilineTextAlignment(.center)
                        .padding(32)
                        .accessibilityIdentifier("noLanguage")
                }
                ForEach(Array(matches.enumerated()), id: \.element) { index, choice in
                    Button { locale = choice } label: {
                        Row(title: choice.displayName, position: .at(index, of: matches.count)) {
                            if isSearching {
                                Text(choice.englishName).typography(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color)
                            }
                            if choice == locale {
                                Icon(.check, size: 20)
                                    .foregroundStyle(palette.primary.color)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .buttonStyle(StadePressStyle())
                    .accessibilityAddTraits(choice == locale ? .isSelected : [])
                    .accessibilityIdentifier("language." + choice.rawValue)
                }
            }
            .frame(maxWidth: 640)
            .padding(EdgeInsets(top: 12, leading: 16, bottom: 32, trailing: 16))
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(palette.background.color)
    }
}

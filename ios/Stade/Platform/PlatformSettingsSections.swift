import StadeKit
import StadeUI
import SwiftUI

struct NotificationSettingsSection: View {
    @Environment(\.appStrings) private var strings
    @Environment(\.openURL) private var openURL
    @Binding var isEnabled: Bool
    @Binding var hidesContent: Bool

    var body: some View {
        PlatformGroup(title: strings(.notificationsSection)) {
            PlatformSwitchRow(
                symbol: isEnabled ? "bell.fill" : "bell.slash.fill", title: strings(.messageNotificationsTitle),
                subtitle: strings(isEnabled ? .notificationsOnSubtitle : .notificationsOffSubtitle),
                position: .top, identifier: "notificationsEnabled", isOn: $isEnabled
            )
            if isEnabled {
                PlatformSwitchRow(
                    symbol: "eye.slash.fill", title: strings(.hideNotificationTitle),
                    subtitle: strings(hidesContent ? .hiddenNotificationSubtitle : .visibleNotificationSubtitle),
                    position: .middle, identifier: "notificationsHideContent", isOn: $hidesContent
                )
            }
            Button {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
            } label: {
                PlatformRow(
                    symbol: "arrow.up.forward.app.fill", title: strings(.systemNotificationsTitle),
                    subtitle: strings(.systemNotificationsSubtitle), position: .bottom
                ) { EmptyView() }
            }
            .buttonStyle(StadePressStyle())
            .accessibilityIdentifier("systemNotifications")
        }
    }
}

struct PrivacySettingsRows: View {
    @Environment(\.appStrings) private var strings
    @Binding var typingSignal: Bool
    @Binding var transportsLocked: Bool
    @Binding var conversationShortcuts: Bool
    var isFirst = true
    var isLast = true

    var body: some View {
        VStack(spacing: 2) {
            PlatformSwitchRow(
                symbol: "keyboard.fill", title: strings(.typingSignalSettingTitle), subtitle: strings(.typingSignalSettingSubtitle),
                position: isFirst ? .top : .middle, identifier: "typingSignal", isOn: $typingSignal
            )
            PlatformSwitchRow(
                symbol: "lock.fill", title: strings(.transportsLockTitle), subtitle: strings(.transportsLockSubtitle),
                position: .middle, identifier: "transportsLock", isOn: $transportsLocked
            )
            PlatformSwitchRow(
                symbol: "hand.tap.fill", title: strings(.conversationShortcutsTitle),
                subtitle: strings(conversationShortcuts ? .conversationShortcutsOnSubtitle : .conversationShortcutsOffSubtitle),
                position: isLast ? .bottom : .middle, identifier: "conversationShortcuts", isOn: $conversationShortcuts
            )
        }
    }
}

struct ScrambleKeypadRow: View {
    @Environment(\.appStrings) private var strings
    @State private var isOn: Bool
    private let preferences: PlatformPreferences
    private let position: GroupPosition

    init(preferences: PlatformPreferences = PlatformPreferences(), position: GroupPosition = .single) {
        self.preferences = preferences
        self.position = position
        _isOn = State(initialValue: preferences.scramblesKeypad)
    }

    var body: some View {
        PlatformSwitchRow(
            symbol: "circle.grid.3x3.fill", title: strings(.scrambleKeypadTitle),
            subtitle: strings(isOn ? .scrambleKeypadOnSubtitle : .scrambleKeypadOffSubtitle),
            position: position, identifier: "scrambleKeypad", isOn: $isOn
        )
        .onChange(of: isOn) { _, isOn in preferences.scramblesKeypad = isOn }
    }
}

struct LanguagePicker: View {
    @Environment(\.appStrings) private var strings
    @Environment(\.stadePalette) private var palette
    @State private var query = ""
    @FocusState private var isSearching: Bool
    @Binding var locale: AppLocale

    var body: some View {
        ScrollView {
            VStack(spacing: 2) {
                search.padding(.bottom, 12)
                let matches = AppLocale.matching(query)
                if matches.isEmpty {
                    Text(strings(.languageSearchNoResults))
                        .platformText(.bodyMedium)
                        .foregroundStyle(palette.onSurfaceVariant.color)
                        .multilineTextAlignment(.center)
                        .padding(32)
                        .accessibilityIdentifier("noLanguage")
                }
                ForEach(Array(matches.enumerated()), id: \.element) { index, choice in
                    Button { locale = choice } label: {
                        PlatformRow(symbol: nil, title: choice.displayName, position: .at(index, of: matches.count)) {
                            if !query.isEmpty {
                                Text(choice.englishName).platformText(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color)
                            }
                            if choice == locale {
                                Image(systemName: "checkmark").font(.system(size: 16, weight: .semibold))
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

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(palette.onSurfaceVariant.color).accessibilityHidden(true)
            TextField(strings(.languageSearchPlaceholder), text: $query)
                .focused($isSearching)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("languageSearch")
            if !query.isEmpty {
                Button {
                    query = ""
                    isSearching = false
                } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .accessibilityLabel(strings(.closeSearch))
            }
        }
        .padding(.leading, 16)
        .frame(minHeight: 48)
        .background(palette.surfaceContainer.color, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

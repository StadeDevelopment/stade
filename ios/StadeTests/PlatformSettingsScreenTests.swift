import StadeKit
import SwiftUI
import Testing
import UIKit
@testable import Stade

@MainActor
@Suite(.serialized)
struct PlatformSettingsScreenTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "stade-tests-" + UUID().uuidString)! }

    @Test func theLanguageIsKeptAndEverythingElseFallsBack() {
        let defaults = defaults()
        #expect(PlatformPreferences(defaults: defaults).locale == .preferred())
        PlatformPreferences(defaults: defaults).locale = .persian
        #expect(defaults.string(forKey: "ui.locale") == "fa")
        #expect(PlatformPreferences(defaults: defaults).locale == .persian)
        defaults.set("xx", forKey: "ui.locale")
        #expect(PlatformPreferences(defaults: defaults).locale == .preferred())
    }

    @Test func aWipeForgetsTheKeypadChoice() {
        let preferences = PlatformPreferences(defaults: defaults())
        #expect(!preferences.scramblesKeypad)
        preferences.scramblesKeypad = true
        #expect(preferences.scramblesKeypad)
        preferences.eraseAfterWipe()
        #expect(!preferences.scramblesKeypad)
    }

    @Test func theAppBundleHoldsEveryLanguage() {
        for locale in AppLocale.allCases { #expect(AppStrings.cached(locale)(.languageTitle) != "languageTitle") }
        #expect(UIImage(named: "StadeyOnion") != nil)
    }

    @Test func settingsSectionsAreDrawnInEveryDirection() async throws {
        for locale in [AppLocale.english, .arabic, .korean] {
            let sections = ScrollView {
                VStack {
                    NotificationSettingsSection(isEnabled: .constant(true), hidesContent: .constant(true))
                    ScrambleKeypadRow(preferences: PlatformPreferences(defaults: defaults()))
                    PrivacySettingsRows(typingSignal: .constant(true), transportsLocked: .constant(false), conversationShortcuts: .constant(true))
                }
                .padding(16)
            }
            let shown = try Snapshotter(sections.appLocale(locale), dark: locale == .korean)
            try await shown.record("settings-\(locale.rawValue)")
            shown.close()
        }
    }

    @Test func otherScreensAreDrawn() async throws {
        let language = try Snapshotter(LanguagePicker(locale: .constant(.persian)).appLocale(.persian))
        try await language.record("language-fa")
        language.close()
        let stadey = try Snapshotter(StadeyScreen().appLocale(.turkish))
        try await stadey.record("stadey-tr")
        stadey.close()
        let gate = try Snapshotter(PinGate(isRequired: true, verify: { _ in false }) { Text("open") }.appLocale(.english))
        try await gate.record("gate-en")
        gate.close()
        let dialog = try Snapshotter(StadeyDialog(purpose: .hide, onCancel: {}, onConfirm: {}).appLocale(.english))
        try await dialog.record("stadey-hide")
        dialog.close()
        let peeking = try Snapshotter(PeekingStadey().frame(maxWidth: .infinity, alignment: .trailing))
        try await Task.sleep(for: .seconds(1))
        try await peeking.record("stadey-peek")
        peeking.close()
    }

    @Test func theModelKeepsPlatformSettingsWhileUnlocked() async throws {
        let tests = AppModelTests()
        let model = await tests.unlockedModel()
        #expect(model.setting(\.transportsLocked).wrappedValue == false)
        model.setting(\.transportsLocked).wrappedValue = true
        model.setting(\.stadeyVisible).wrappedValue = false
        for _ in 0..<200 where !model.snapshot.settings.platform.transportsLocked || model.snapshot.settings.platform.stadeyVisible {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.snapshot.settings.platform.transportsLocked && !model.snapshot.settings.platform.stadeyVisible)
        #expect(await model.makeRadar() != nil)
        model.lockNow()
        await tests.settle(model)
        #expect(await model.makeRadar() == nil)
    }
}

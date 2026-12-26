import Foundation
import StadeKit

struct PlatformPreferences {
    private static let localeKey = "ui.locale"
    private static let scrambleKey = "security.scrambleKeypad"

    nonisolated(unsafe) var defaults = UserDefaults.standard

    var locale: AppLocale {
        get { defaults.string(forKey: Self.localeKey).flatMap(AppLocale.init) ?? .preferred() }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.localeKey) }
    }

    var scramblesKeypad: Bool {
        get { defaults.bool(forKey: Self.scrambleKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.scrambleKey) }
    }

    func eraseAfterWipe() { defaults.removeObject(forKey: Self.scrambleKey) }
}

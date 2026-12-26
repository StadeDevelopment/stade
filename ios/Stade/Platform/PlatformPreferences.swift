import Foundation
import StadeKit

struct PlatformPreferences {
    private static let localeKey = "ui.locale"
    private static let scrambleKey = "security.scrambleKeypad"
    private static let coverKey = "security.privacyCover"

    nonisolated(unsafe) var defaults = UserDefaults.standard

    var locale: AppLocale {
        get { defaults.string(forKey: Self.localeKey).flatMap(AppLocale.init) ?? .preferred() }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.localeKey) }
    }

    var scramblesKeypad: Bool {
        get { defaults.bool(forKey: Self.scrambleKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.scrambleKey) }
    }

    var hidesContentWhileInactive: Bool {
        get { defaults.object(forKey: Self.coverKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.coverKey) }
    }

    func eraseAfterWipe() {
        defaults.removeObject(forKey: Self.scrambleKey)
        defaults.removeObject(forKey: Self.coverKey)
    }
}

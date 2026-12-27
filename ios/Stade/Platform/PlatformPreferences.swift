import Foundation
import StadeKit

struct PlatformPreferences {
    private static let localeKey = "ui.locale"
    private static let wipeKey = "wipe.unfinished"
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

    var isWiping: Bool {
        get { defaults.bool(forKey: Self.wipeKey) }
        nonmutating set { if newValue { defaults.set(true, forKey: Self.wipeKey) } else { defaults.removeObject(forKey: Self.wipeKey) } }
    }

    func eraseAfterWipe() { defaults.removeObject(forKey: Self.scrambleKey) }
}

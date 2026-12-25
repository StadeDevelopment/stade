import Foundation
import StadeUI
import UIKit

enum AppTheme: String, CaseIterable {
    case system
    case light
    case dark

    var style: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}

struct Preferences {
    private static let languageKey = "ui.locale"
    private static let themeKey = "ui.themeMode"

    let defaults: UserDefaults

    var language: StadeLanguage {
        get { defaults.string(forKey: Self.languageKey).flatMap(StadeLanguage.init) ?? .preferred() }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.languageKey) }
    }

    var theme: AppTheme {
        get { defaults.string(forKey: Self.themeKey).flatMap(AppTheme.init) ?? .system }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.themeKey) }
    }
}

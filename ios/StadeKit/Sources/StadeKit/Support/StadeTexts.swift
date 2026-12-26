import Foundation
import StadeUI

public struct StadeTexts: Sendable {
    public let language: StadeLanguage
    private let table: Localizer

    init(_ language: StadeLanguage) {
        self.language = language
        table = Localizer(language: language, bundle: .module)
    }

    public var locale: Locale { language.locale }
    public var isRightToLeft: Bool { locale.language.characterDirection == .rightToLeft }

    var keys: Set<String> { Set(table.keys) }

    func text(_ key: String) -> String { table.text(key) }

    public func callAsFunction(_ key: TextKey) -> String { table.text(key.rawValue) }
    public func callAsFunction(_ key: TextKey, _ arguments: any CVarArg...) -> String { table.text(key.rawValue, arguments) }
    public func plural(_ key: TextKey, _ count: Int) -> String { table.plural(key.rawValue, count) }
}

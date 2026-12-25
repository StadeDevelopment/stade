import Foundation
import StadeUI

public enum StadeResources {
    public static func localizer(_ language: StadeLanguage) -> Localizer {
        Localizer(language: language, bundle: .module)
    }

    public static func licenses() throws -> LicenseCatalog {
        guard let root = Bundle.module.url(forResource: "Licenses", withExtension: nil) else {
            throw LicenseCatalogFailure.missing
        }
        return try LicenseCatalog(root: root, product: "stade")
    }
}

public extension Localizer {
    func callAsFunction(_ key: TextKey) -> String { text(key.rawValue) }
    func callAsFunction(_ key: TextKey, _ arguments: any CVarArg...) -> String { text(key.rawValue, arguments) }
    func plural(_ key: TextKey, _ count: Int) -> String { plural(key.rawValue, count) }
}

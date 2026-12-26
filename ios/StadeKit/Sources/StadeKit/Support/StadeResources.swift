import Foundation
import StadeUI

public enum StadeResources {
    public static func localizer(_ language: StadeLanguage) -> StadeTexts {
        StadeTexts(language)
    }

    public static func licenses() throws -> LicenseCatalog {
        guard let root = Bundle.module.url(forResource: "Licenses", withExtension: nil) else {
            throw LicenseCatalogFailure.missing
        }
        return try LicenseCatalog(root: root, product: "stade")
    }
}

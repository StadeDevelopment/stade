import Foundation
import StadeUI
import Testing
@testable import StadeKit

@Suite("Texts and licences")
struct ResourceTests {
    @Test func bothLanguagesHaveEveryText() {
        let english = StadeResources.localizer(.english), turkish = StadeResources.localizer(.turkish)
        #expect(english.keys == turkish.keys)
        for key in TextKey.allCases {
            #expect(english.keys.contains(key.rawValue) || english.keys.contains(key.rawValue + ".other"), "\(key.rawValue)")
        }
        let used = Set(TextKey.allCases.map(\.rawValue))
        #expect(english.keys.allSatisfy { used.contains(String($0.split(separator: ".")[0])) })
        for key in english.keys {
            #expect(arguments(in: english.text(key)) == arguments(in: turkish.text(key)), "\(key)")
        }
    }

    @Test func pluralsAndArgumentsAreFilledIn() {
        let english = StadeResources.localizer(.english), turkish = StadeResources.localizer(.turkish)
        #expect(english.plural(.unread, 1) == "1 unread message")
        #expect(turkish.plural(.unread, 3) == "3 okunmamış mesaj")
        #expect(turkish(.newPinSubtitle, 6, 16) == "6-16 haneli bir şifre belirle.")
    }

    @Test func licencesAreComplete() throws {
        let catalog = try StadeResources.licenses()
        #expect(catalog.components.count == 102)
        #expect(catalog.components.prefix(2).map(\.name) == ["Stade", "Stade Core"])
        for component in catalog.components {
            #expect(!component.texts.isEmpty)
            for digest in component.texts { #expect(try !catalog.text(digest).isEmpty) }
        }
    }

    private func arguments(in text: String) -> [String] {
        text.matches(of: /%(?:\d\$)?[@d]/).map { String($0.output) }.sorted()
    }
}

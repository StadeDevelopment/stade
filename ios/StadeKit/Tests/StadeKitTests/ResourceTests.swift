import Foundation
import StadeUI
import Testing
@testable import StadeKit

@Suite("Texts and licences")
struct ResourceTests {
    @Test func everyLanguageHasEveryText() {
        let english = StadeTexts(.english)
        let plain = english.keys.filter { !$0.hasSuffix(".one") }
        for language in AppLocale.allCases {
            let texts = StadeTexts(language)
            #expect(texts.keys.isSuperset(of: plain), "\(language)")
            #expect(texts.keys.isSubset(of: english.keys), "\(language)")
            #expect(texts.isRightToLeft == [.persian, .arabic].contains(language))
            for key in TextKey.allCases {
                #expect(!texts(key).isEmpty, "\(language) \(key.rawValue)")
                #expect(arguments(in: texts(key)) == arguments(in: english(key)), "\(language) \(key.rawValue)")
            }
        }
    }

    @Test func noTextIsLeftOver() {
        let used = Set(TextKey.allCases.map(\.rawValue))
        let counted = ["remainingSeconds", "remainingMinutes", "remainingHours"]
        let rest = StadeTexts(.english).keys.filter { !used.contains(String($0.split(separator: ".")[0])) && !$0.hasPrefix("sessionTimeout.") }
        #expect(rest == Set(counted))
    }

    @Test func translationsAreNotEnglishCopies() {
        let english = StadeTexts(.english)
        for language in [AppLocale.korean, .persian, .arabic] {
            let texts = StadeTexts(language)
            let copies = TextKey.allCases.filter { texts($0) == english($0) && english($0).filter(\.isLetter).count > 14 }
            #expect(copies.isEmpty, "\(language) \(copies)")
        }
    }

    @Test func countsAndArgumentsAreFilledIn() {
        let english = StadeTexts(.english), turkish = StadeTexts(.turkish)
        #expect(english.plural(.unread, 1) == "1 unread message")
        #expect(turkish.plural(.unread, 3) == "3 okunmamış mesaj")
        #expect(turkish(.setPinSubtitle, 6, 16) == "6-16 haneli bir şifre belirle.")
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
        Array(Set(text.matches(of: /\{\d\}/).map { String($0.output) })).sorted()
    }
}

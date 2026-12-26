import Foundation
import Testing
@testable import StadeKit

private struct LanguageGolden: Decodable {
    struct Entry: Decodable {
        let code: String
        let rtl: Bool
        let name: String
        let english: String
    }
    struct Query: Decodable {
        let query: String
        let matches: [String]
    }
    let locales: [Entry]
    let queries: [Query]
}

private struct StringSample: Decodable {
    let name: String
    let arguments: [String]
    let numeric: [Bool]
    let text: String
}

@Suite struct PlatformSettingsTests {
    @Test func languagesMatchKotlin() throws {
        let golden: LanguageGolden = try Golden.load("languages")
        #expect(golden.locales.map(\.code) == AppLocale.allCases.map(\.rawValue))
        for (expected, locale) in zip(golden.locales, AppLocale.allCases) {
            #expect(expected.rtl == locale.isRightToLeft && expected.name == locale.displayName && expected.english == locale.englishName)
        }
        for query in golden.queries { #expect(AppLocale.matching(query.query).map(\.rawValue) == query.matches, "\(query.query)") }
        #expect(AppLocale.preferred(from: ["ar-EG", "tr"]) == .arabic)
        #expect(AppLocale.preferred(from: ["de-DE", "tr"]) == .english)
        #expect(AppLocale.preferred(from: []) == .english)
    }

    @Test func everyLanguageHoldsEveryText() {
        let singular = AppStrings(.english).keys.filter { $0.hasSuffix(".one") }
        for locale in AppLocale.allCases {
            let strings = AppStrings(locale)
            #expect(strings.keys.isSuperset(of: AppText.allCases.map(\.rawValue)))
            #expect(strings.keys.union(singular) == AppStrings(.english).keys)
            for seconds in SessionSettings.autoLockOptions { #expect(!strings.autoLock(seconds: seconds).hasPrefix("sessionTimeout")) }
        }
    }

    @Test func filledTextsMatchKotlin() throws {
        let golden: [String: [StringSample]] = try Golden.load("stringsamples")
        #expect(golden.count == AppLocale.allCases.count)
        for (code, samples) in golden {
            let strings = AppStrings(try #require(AppLocale(rawValue: code)))
            #expect(samples.count > 400)
            for sample in samples {
                let numbers = sample.arguments.compactMap { Int($0) }
                let text: String
                if sample.name == "formatRemainingTime" { text = strings.remaining(seconds: numbers[0]) }
                else if sample.name == "sessionTimeoutLabel" { text = strings.autoLock(seconds: numbers[0]) }
                else {
                    let key = try #require(AppText(rawValue: sample.name))
                    switch (sample.numeric, sample.arguments.count) {
                    case ([true], _): text = strings(key, numbers[0])
                    case (_, 1): text = strings(key, sample.arguments[0])
                    case (_, 2): text = strings(key, sample.arguments[0], sample.arguments[1])
                    default: text = strings(key, sample.arguments[0], sample.arguments[1], sample.arguments[2])
                    }
                }
                #expect(text == sample.text, "\(code) \(sample.name) \(sample.arguments)")
            }
        }
    }

    @Test func placeholdersInsideArgumentsStayAsTheyAre() {
        #expect(AppStrings.fill("{0} and {1}", ["{1}", "{0}"]) == "{1} and {0}")
        #expect(AppStrings.fill("{9} {x} {", ["a"]) == "{9} {x} {")
    }

    @Test func oldSettingsStillOpenWithKotlinDefaults() throws {
        let old = Data(#"{"autoLockSeconds":60,"allowsLocalConnections":true,"invitationsOpenUntil":5}"#.utf8)
        let settings = try JSONDecoder().decode(SessionSettings.self, from: old)
        #expect(settings.autoLockSeconds == 60 && settings.platform == PlatformSettings())
        #expect(settings.platform.notificationsHideContent && settings.platform.torEnabled && !settings.platform.transportsLocked)
        let partial = Data(#"{"platform":{"radarInvisible":true,"future":1}}"#.utf8)
        #expect(try JSONDecoder().decode(SessionSettings.self, from: partial).platform.radarInvisible)
    }

    @Test func settingsSurviveLockingAndBackup() async throws {
        let ada = try await TestDevice("Ada"), copy = try await TestDevice()
        defer {
            ada.remove()
            copy.remove()
        }
        try await ada.session.update {
            $0.platform.radarInvisible = true
            $0.platform.mutedChats = [ChatKey.contact("someone"), ChatKey.group("one")]
        }
        await ada.session.lock()
        #expect(try await ada.session.unlock(pin: SyntheticPin.current) == .success)
        let kept = try await ada.session.snapshot().settings.platform
        #expect(kept.radarInvisible && kept.mutedChats == ["someone", "grp_one"])
        let file = ada.directory.appendingPathComponent("copy.stadeios")
        #expect(try await ada.session.exportBackup(to: file, passphrase: "synthetic passphrase", pin: SyntheticPin.current) == .success)
        try await copy.session.restoreBackup(from: file, passphrase: "synthetic passphrase", pin: SyntheticPin.current)
        #expect(try await copy.session.snapshot().settings.platform == kept)
    }

    @Test func removingAPersonForgetsTheMute() async throws {
        let ada = try await TestDevice("Ada"), bo = try await TestDevice("Bo")
        defer {
            ada.remove()
            bo.remove()
        }
        let id = try await ada.session.accept(bo.session.invitation(addresses: []), alias: "").contactID
        try await ada.session.update { $0.platform.mutedChats = [id, "other"] }
        try await ada.session.removeContact(id)
        #expect(try await ada.session.snapshot().settings.platform.mutedChats == ["other"])
    }
}

@Suite struct KeypadOrderTests {
    @Test func scramblingKeepsEveryDigitOnce() {
        #expect(KeypadOrder.digits(scrambled: false) == ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"])
        let orders = Set((0..<50).map { _ in KeypadOrder.digits(scrambled: true) })
        #expect(orders.count > 1)
        #expect(orders.allSatisfy { $0.sorted() == KeypadOrder.standard.sorted() })
    }
}

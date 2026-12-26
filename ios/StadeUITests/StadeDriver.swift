import StadeKit
import XCTest

@MainActor
final class StadeDriver {
    let app = XCUIApplication()
    private let pin: [Int]
    private let duressPin: [Int]

    init() {
        let first = (0..<6).map { _ in Int.random(in: 0...9) }
        pin = first
        duressPin = first.map { ($0 + 5) % 10 }
    }

    func launch(_ language: String, theme: String = "light", extra: [String] = []) {
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-ui.themeMode", theme] + extra
        app.launch()
    }

    func startFresh(_ language: String) {
        launch(language)
        if app.buttons["reset"].waitForExistence(timeout: 5) {
            app.buttons["reset"].tap()
            app.alerts.buttons[language == "tr" ? "Sıfırla ve sil" : "Reset and wipe"].tap()
        }
        XCTAssertTrue(app.textFields["nickname"].waitForExistence(timeout: 20))
    }

    func createIdentity(_ nickname: String) {
        type(nickname, into: app.textFields["nickname"])
        app.buttons["continue"].tap()
        enterPin()
        XCTAssertTrue(app.buttons["back"].waitForExistence(timeout: 5))
        enterPin()
        XCTAssertTrue(app.buttons["lockNow"].waitForExistence(timeout: 30))
    }

    func enterPin(wrong: Bool = false) { enter(wrong ? [(pin[0] + 1) % 10] + pin.dropFirst() : pin) }

    func enterDuressPin() { enter(duressPin) }

    private func enter(_ digits: [Int]) {
        XCTAssertTrue(app.buttons["submitPin"].waitForExistence(timeout: 15))
        for digit in digits {
            let key = app.buttons[String(digit)]
            reveal(key)
            key.tap()
        }
        reveal(app.buttons["submitPin"])
        app.buttons["submitPin"].tap()
    }

    func openInvitation(from name: String, as alias: String = "") throws {
        let owner = try LocalIdentity.generate(nickname: name, createdAt: 0)
        try open(Invitation.create(owner: owner, addresses: []))
        XCTAssertTrue(element("notice").waitForExistence(timeout: 20))
        if !alias.isEmpty { type(alias, into: app.textFields["contactAlias"]) }
        reveal(app.buttons["acceptInvite"])
        app.buttons["acceptInvite"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", alias.isEmpty ? name : alias)).firstMatch
            .waitForExistence(timeout: 10))
    }

    func open(_ code: String) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stadeid")
        try Data(code.utf8).write(to: file)
        app.open(file)
        if app.buttons["submitPin"].waitForExistence(timeout: 10) { enterPin() }
    }

    func choosePhoto() {
        app.buttons["choosePhoto"].tap()
        let picture = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo'")).firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 30))
        picture.tap()
        XCTAssertTrue(element("photoDraft").waitForExistence(timeout: 20))
    }

    func tab(_ index: Int) { app.tabBars.buttons.element(boundBy: index).tap() }

    func reveal(_ element: XCUIElement) {
        for _ in 0..<10 where !element.isHittable { app.swipeUp(velocity: .slow) }
    }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func chat(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'chat' AND label BEGINSWITH %@", name)).firstMatch
    }

    func message(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'message' AND label CONTAINS %@", text)).firstMatch
    }

    func type(_ text: String, into element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        element.tap()
        element.typeText(text)
    }
}

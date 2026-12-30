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
            confirm(language == "tr" ? "Sıfırla ve sil" : "Reset and wipe")
        }
        XCTAssertTrue(app.textFields["nickname"].waitForExistence(timeout: 20))
    }

    func createIdentity(_ nickname: String) {
        type(nickname, into: app.textFields["nickname"])
        app.buttons["continue"].tap()
        enterPin()
        XCTAssertTrue(title("Confirm PIN", "PIN'i doğrula").waitForExistence(timeout: 5))
        confirmPin()
        answerNotificationQuestion()
        XCTAssertTrue(app.buttons["skipOfficialStadium"].waitForExistence(timeout: 30))
        app.buttons["skipOfficialStadium"].tap()
        XCTAssertTrue(app.buttons["openSettings"].waitForExistence(timeout: 30))
    }

    private func answerNotificationQuestion() {
        let question = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if question.waitForExistence(timeout: 8) { question.buttons.element(boundBy: 1).tap() }
    }

    func passGate() {
        XCTAssertTrue(app.buttons["gate0"].waitForExistence(timeout: 10))
        for digit in pin {
            let key = app.buttons["gate\(digit)"]
            reveal(key)
            key.tap()
        }
        app.buttons["gateSubmit"].tap()
        XCTAssertTrue(app.buttons["gateSubmit"].waitForNonExistence(timeout: 20))
    }

    var pinEntry: XCUIElement { element("pinDots") }

    func title(_ texts: String...) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "identifier == 'pinTitle' AND label IN %@", texts)).firstMatch
    }

    func enterPin(wrong: Bool = false) { enter(wrong ? [(pin[0] + 1) % 10] + pin.dropFirst() : pin, submits: true) }

    func enterDuressPin() { enter(duressPin, submits: true) }

    func confirmPin() { enter(pin, submits: false) }

    func confirmDuressPin() { enter(duressPin, submits: false) }

    private func enter(_ digits: [Int], submits: Bool) {
        XCTAssertTrue(pinEntry.waitForExistence(timeout: 15))
        for digit in digits {
            let key = app.buttons[String(digit)]
            reveal(key)
            key.tap()
        }
        guard submits else { return }
        XCTAssertTrue(app.buttons["submitPin"].waitForExistence(timeout: 5))
        reveal(app.buttons["submitPin"])
        app.buttons["submitPin"].tap()
    }

    func openInvitation(from name: String) throws {
        let owner = try LocalIdentity.generate(nickname: name, createdAt: 0)
        if UIDevice.current.userInterfaceIdiom != .pad { openChats() }
        try open(Invitation.create(owner: owner, addresses: []))
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertTrue(element("notice").waitForExistence(timeout: 20))
            reveal(app.textFields["contactAlias"])
            type(name, into: app.textFields["contactAlias"])
            reveal(app.buttons["acceptInvite"])
            app.buttons["acceptInvite"].tap()
        } else {
            XCTAssertTrue(app.buttons["incomingConfirm"].waitForExistence(timeout: 20))
            XCTAssertEqual(app.textFields["incomingName"].value as? String, name)
            XCTAssertFalse(app.buttons["incomingAdd"].isEnabled)
            app.buttons["incomingConfirm"].tap()
            app.buttons["incomingAdd"].tap()
            XCTAssertTrue(element("notice").waitForExistence(timeout: 10))
            app.buttons["incomingClose"].tap()
        }
        XCTAssertTrue(chat(name).waitForExistence(timeout: 10))
    }

    func open(_ code: String) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stadeid")
        try Data(code.utf8).write(to: file)
        app.open(file)
        if pinEntry.waitForExistence(timeout: 10) { enterPin() }
    }

    func choosePhoto() {
        app.buttons["choosePhoto"].tap()
        let picture = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo'")).firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 30))
        picture.tap()
        XCTAssertTrue(app.buttons["Add"].waitForExistence(timeout: 5))
        app.buttons["Add"].tap()
        XCTAssertTrue(element("photoDraft").waitForExistence(timeout: 20))
    }

    func back() { app.buttons["back"].tap() }

    func openChats() {
        for _ in 0..<4 where !app.buttons["openChats"].waitForExistence(timeout: 2) { back() }
        app.buttons["openChats"].tap()
        XCTAssertTrue(app.buttons["openSettings"].waitForExistence(timeout: 5))
    }

    func openAddContact() {
        openChats()
        app.buttons["create"].tap()
        XCTAssertTrue(app.buttons["createContact"].waitForExistence(timeout: 5))
        app.buttons["createContact"].tap()
        XCTAssertTrue(app.buttons["shareInvite"].waitForExistence(timeout: 10))
    }

    func openSettings(_ section: String? = nil) {
        openChats()
        app.buttons["openSettings"].tap()
        XCTAssertTrue(app.buttons["copyFingerprint"].waitForExistence(timeout: 5))
        guard let section else { return }
        reveal(app.buttons[section])
        app.buttons[section].tap()
        XCTAssertTrue(app.buttons["copyFingerprint"].waitForNonExistence(timeout: 5))
        if section == "securityTitle" { passGate() }
    }

    func confirm(_ label: String) {
        let button = app.buttons.matching(NSPredicate(format: "identifier == 'dialogConfirm' AND label == %@", label)).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
    }

    func pullUp() {
        let list = element("messageList")
        list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
            .press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)))
    }

    func swipeToReply(_ message: XCUIElement) {
        message.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: message.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)))
    }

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

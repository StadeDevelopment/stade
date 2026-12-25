import XCTest

@MainActor
final class JourneyTests: XCTestCase {
    private let driver = StadeDriver()
    private var app: XCUIApplication { driver.app }

    override func setUp() async throws { continueAfterFailure = false }

    func testConversationJourney() throws {
        driver.startFresh("en")
        driver.createIdentity("Synthetic")
        XCTAssertTrue(driver.element("offlineNotice").exists)
        app.buttons["addFirstContact"].tap()
        XCTAssertTrue(driver.element("identityCode").waitForExistence(timeout: 5))
        XCTAssertNotNil(app.staticTexts["ownStadeID"].label.range(of: "^STADE(-[0-9A-Z]{4}){3}$", options: .regularExpression))
        rejectBadCodes()
        try driver.openInvitation(from: "Bora")
        writeMessage()
        replyAndReact()
        useVanishingMessages()
        relaunchKeepsData()
        backgroundLocks()
        verifyAndRename()
        changeAutoLock()
        turnOnLocalConnection()
        deleteContact()
        openLicences()
        wipe()
    }

    func testDuressPinErasesEverything() throws {
        driver.startFresh("en")
        driver.createIdentity("Synthetic")
        try driver.openInvitation(from: "Bora")
        driver.tab(2)
        driver.reveal(app.buttons["duressPin"])
        XCTAssertTrue(app.buttons["duressPin"].label.contains("Not set"))
        app.buttons["duressPin"].tap()
        XCTAssertTrue(app.navigationBars["Current PIN"].waitForExistence(timeout: 5))
        driver.enterPin()
        XCTAssertTrue(app.navigationBars["Duress PIN"].waitForExistence(timeout: 5))
        driver.enterPin()
        XCTAssertTrue(app.navigationBars["Confirm duress PIN"].waitForExistence(timeout: 5))
        driver.enterPin()
        XCTAssertTrue(app.staticTexts["The PIN and the duress PIN must be different"].waitForExistence(timeout: 20))
        driver.enterDuressPin()
        XCTAssertTrue(app.navigationBars["Confirm duress PIN"].waitForExistence(timeout: 5))
        driver.enterDuressPin()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'duressPin' AND label CONTAINS 'erases Stade'")).firstMatch
            .waitForExistence(timeout: 20))
        app.terminate()
        app.launch()
        driver.enterDuressPin()
        XCTAssertTrue(app.textFields["nickname"].waitForExistence(timeout: 20))
        XCTAssertEqual(app.alerts.count, 0)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.textFields["nickname"].waitForExistence(timeout: 20))
    }

    private func rejectBadCodes() {
        let field = app.textFields["inviteCode"]
        driver.reveal(field)
        driver.type("HELLO", into: field)
        app.typeText("\n")
        driver.reveal(app.buttons["acceptInvite"])
        app.buttons["acceptInvite"].tap()
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["error"].label.contains("STADE2-"))
    }

    private func writeMessage() {
        driver.tab(0)
        driver.chat("Bora").tap()
        driver.type("Hello from a synthetic test", into: driver.element("composer"))
        app.buttons["send"].tap()
        let message = driver.element("message")
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(message.label.contains("Hello from a synthetic test"), message.label)
        XCTAssertTrue(message.label.contains("Not sent"), message.label)
        XCTAssertFalse(message.label.contains("Delivered"))
        XCTAssertTrue(driver.element("offlineNotice").exists)
    }

    private func replyAndReact() {
        let message = driver.element("message")
        message.doubleTap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'message' AND label CONTAINS 'You reacted with ❤️'"))
            .firstMatch.waitForExistence(timeout: 5))
        message.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Reply"].waitForExistence(timeout: 5))
        app.buttons["Reply"].tap()
        XCTAssertTrue(driver.element("replyBanner").waitForExistence(timeout: 5))
        driver.type("A synthetic answer", into: driver.element("composer"))
        app.buttons["send"].tap()
        XCTAssertTrue(driver.message("Reply to You: Hello from a synthetic test").waitForExistence(timeout: 5))
        XCTAssertFalse(driver.element("replyBanner").exists)
    }

    private func useVanishingMessages() {
        app.buttons["vanish"].tap()
        app.buttons["30 minutes"].tap()
        XCTAssertTrue(driver.element("vanishBanner").waitForExistence(timeout: 5))
        driver.type("This one vanishes", into: driver.element("composer"))
        app.buttons["send"].tap()
        XCTAssertTrue(driver.message("This one vanishes, Vanishing").waitForExistence(timeout: 5))
        app.buttons["vanish"].tap()
        app.alerts.buttons["Turn off"].tap()
        XCTAssertTrue(driver.message("This one vanishes").waitForNonExistence(timeout: 5))
        XCTAssertFalse(driver.element("vanishBanner").exists)
        XCTAssertTrue(driver.message("A synthetic answer").exists)
    }

    private func turnOnLocalConnection() {
        driver.reveal(app.switches["localConnection"])
        app.switches["localConnection"].switches.firstMatch.tap()
        let state = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'On'")).firstMatch
        XCTAssertTrue(state.waitForExistence(timeout: 10))
        driver.tab(0)
        XCTAssertTrue(driver.element("localNotice").waitForExistence(timeout: 5))
        driver.chat("Bora Work").tap()
        app.buttons["contactInfo"].tap()
        driver.reveal(app.buttons["connectContact"])
        app.buttons["connectContact"].tap()
        driver.type("8.8.8.8", into: app.textFields["peerAddress"])
        app.buttons["connect"].tap()
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["error"].label.contains("local address"))
        app.navigationBars.buttons["cancel"].firstMatch.tap()
        app.buttons["close"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        driver.tab(2)
        driver.reveal(app.switches["localConnection"])
        app.switches["localConnection"].switches.firstMatch.tap()
        XCTAssertTrue(state.waitForNonExistence(timeout: 10))
    }

    private func relaunchKeepsData() {
        app.terminate()
        app.launch()
        driver.enterPin(wrong: true)
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 20))
        driver.enterPin()
        XCTAssertTrue(driver.chat("Bora").waitForExistence(timeout: 20))
        XCTAssertTrue(driver.chat("Bora").label.contains("A synthetic answer"))
    }

    private func backgroundLocks() {
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["submitPin"].waitForExistence(timeout: 10))
        XCTAssertFalse(driver.chat("Bora").exists)
        driver.enterPin()
        XCTAssertTrue(driver.chat("Bora").waitForExistence(timeout: 20))
    }

    private func verifyAndRename() {
        driver.chat("Bora").tap()
        app.buttons["contactInfo"].tap()
        XCTAssertTrue(app.staticTexts["safetyNumber"].waitForExistence(timeout: 5))
        app.switches["verify"].switches.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Verified"].waitForExistence(timeout: 5))
        app.buttons["scanStadeID"].tap()
        XCTAssertTrue(driver.element("cameraFallback").waitForExistence(timeout: 5))
        app.buttons["cancel"].tap()
        app.buttons["rename"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText(" Work")
        app.alerts.buttons["Save"].tap()
        XCTAssertTrue(app.navigationBars["Bora Work"].waitForExistence(timeout: 5))
        app.buttons["close"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(driver.chat("Bora Work").waitForExistence(timeout: 5))
    }

    private func changeAutoLock() {
        driver.tab(2)
        app.buttons["settingsAutoLock"].tap()
        app.buttons.matching(identifier: "5 minutes").firstMatch.tap()
        XCTAssertTrue(app.buttons["settingsAutoLock"].label.contains("5 minutes"))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["settingsAutoLock"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["submitPin"].exists)
    }

    private func deleteContact() {
        driver.tab(0)
        driver.chat("Bora Work").tap()
        app.buttons["contactInfo"].tap()
        XCTAssertTrue(app.buttons["deleteContact"].waitForExistence(timeout: 5))
        driver.reveal(app.buttons["deleteContact"])
        app.buttons["deleteContact"].tap()
        app.alerts.buttons["Delete contact"].tap()
        XCTAssertTrue(app.buttons["addFirstContact"].waitForExistence(timeout: 10))
    }

    private func openLicences() {
        driver.tab(2)
        driver.reveal(app.buttons["licenses"])
        app.buttons["licenses"].tap()
        let core = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Stade Core'")).firstMatch
        XCTAssertTrue(core.waitForExistence(timeout: 10))
        core.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'GNU GENERAL PUBLIC LICENSE'")).firstMatch
            .waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    private func wipe() {
        driver.reveal(app.buttons["wipe"])
        app.buttons["wipe"].tap()
        app.alerts.buttons["Erase everything"].tap()
        XCTAssertTrue(app.textFields["nickname"].waitForExistence(timeout: 15))
    }
}

import XCTest

@MainActor
final class JourneyTests: XCTestCase {
    private let driver = StadeDriver()
    private var app: XCUIApplication { driver.app }

    override func setUp() async throws { continueAfterFailure = false }

    func testConversationJourney() throws {
        driver.startFresh("en")
        driver.createIdentity("Synthetic")
        XCTAssertTrue(driver.element("torNotice").waitForExistence(timeout: 5))
        XCTAssertTrue(driver.element("noContacts").exists)
        driver.openAddContact()
        XCTAssertFalse(driver.element("identityCode").exists)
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
        setDuressPin()
        app.terminate()
        app.launch()
        driver.enterDuressPin()
        XCTAssertTrue(app.textFields["nickname"].waitForExistence(timeout: 20))
        XCTAssertEqual(app.alerts.count, 0)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.textFields["nickname"].waitForExistence(timeout: 20))
    }

    func testDuressPinErasesDuringALockout() throws {
        driver.startFresh("en")
        driver.createIdentity("Synthetic")
        setDuressPin()
        app.terminate()
        app.launch()
        let lockout = app.staticTexts.matching(NSPredicate(format: "identifier == 'error' AND label BEGINSWITH 'Retry in'")).firstMatch
        for _ in 0..<3 { driver.enterPin(wrong: true) }
        XCTAssertTrue(lockout.waitForExistence(timeout: 20))
        XCTAssertTrue(lockout.waitForNonExistence(timeout: 20))
        driver.enterPin(wrong: true)
        XCTAssertTrue(lockout.waitForExistence(timeout: 20))
        driver.enterPin(wrong: true)
        XCTAssertTrue(driver.pinEntry.waitForExistence(timeout: 10))
        XCTAssertTrue(lockout.exists)
        driver.enterDuressPin()
        XCTAssertTrue(app.textFields["nickname"].waitForExistence(timeout: 20))
        XCTAssertEqual(app.alerts.count, 0)
    }

    private func setDuressPin() {
        driver.openSettings("securityTitle")
        driver.reveal(app.buttons["duressPin"])
        XCTAssertTrue(app.buttons["duressPin"].label.contains("Not set"))
        app.buttons["duressPin"].tap()
        XCTAssertTrue(driver.title("Enter current PIN").waitForExistence(timeout: 5))
        driver.enterPin()
        XCTAssertTrue(driver.title("Set duress PIN").waitForExistence(timeout: 5))
        driver.enterPin()
        XCTAssertTrue(driver.title("Confirm duress PIN").waitForExistence(timeout: 5))
        driver.confirmPin()
        XCTAssertTrue(app.staticTexts["Duress PIN can't match your real PIN"].waitForExistence(timeout: 20))
        driver.enterDuressPin()
        XCTAssertTrue(driver.title("Confirm duress PIN").waitForExistence(timeout: 5))
        driver.confirmDuressPin()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'duressPin' AND label CONTAINS 'wipes this device'")).firstMatch
            .waitForExistence(timeout: 20))
    }

    private func rejectBadCodes() {
        let field = driver.element("inviteCode")
        driver.reveal(field)
        driver.type("HELLO", into: field)
        driver.reveal(app.textFields["contactAlias"])
        driver.type("Nobody", into: app.textFields["contactAlias"])
        app.typeText("\n")
        driver.reveal(app.buttons["acceptInvite"])
        app.buttons["acceptInvite"].tap()
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["error"].label.contains("STADE2-"))
    }

    private func writeMessage() {
        driver.openChats()
        driver.chat("Bora").tap()
        driver.type("Hello from a synthetic test", into: driver.element("composer"))
        app.buttons["send"].tap()
        let message = driver.element("message")
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(message.label.contains("Hello from a synthetic test"), message.label)
        XCTAssertTrue(message.label.contains("Not sent"), message.label)
        XCTAssertFalse(message.label.contains("Delivered"))
    }

    private func replyAndReact() {
        let message = driver.element("message")
        message.doubleTap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'message' AND label CONTAINS 'You reacted with ❤️'"))
            .firstMatch.waitForExistence(timeout: 5))
        message.press(forDuration: 1)
        XCTAssertTrue(app.buttons["copyMessage"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Remove ❤️"].exists)
        app.buttons["cancelSelection"].tap()
        driver.swipeToReply(message)
        XCTAssertTrue(driver.element("replyBanner").waitForExistence(timeout: 5))
        driver.type("A synthetic answer", into: driver.element("composer"))
        app.buttons["send"].tap()
        XCTAssertTrue(driver.message("Reply to You: Hello from a synthetic test").waitForExistence(timeout: 5))
        XCTAssertFalse(driver.element("replyBanner").exists)
    }

    private func useVanishingMessages() {
        XCTAssertFalse(driver.element("vanishBanner").exists)
        XCTAssertFalse(app.buttons["30 minutes"].exists)
        driver.pullUp()
        XCTAssertTrue(app.buttons["30 minutes"].waitForExistence(timeout: 5))
        app.buttons["30 minutes"].tap()
        XCTAssertTrue(driver.element("vanishBanner").waitForExistence(timeout: 5))
        driver.type("This one vanishes", into: driver.element("composer"))
        app.buttons["send"].tap()
        XCTAssertTrue(driver.message("This one vanishes, Vanishing").waitForExistence(timeout: 5))
        driver.pullUp()
        driver.confirm("Turn off")
        XCTAssertTrue(driver.message("This one vanishes").waitForNonExistence(timeout: 5))
        XCTAssertFalse(driver.element("vanishBanner").exists)
        XCTAssertTrue(driver.message("A synthetic answer").exists)
    }

    private func turnOnLocalConnection() {
        driver.openSettings("transportsTitle")
        app.switches["localConnection"].tap()
        let state = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'running'")).firstMatch
        XCTAssertTrue(state.waitForExistence(timeout: 10))
        driver.openChats()
        driver.chat("Bora Work").tap()
        app.buttons["contactInfo"].tap()
        driver.reveal(app.buttons["connectContact"])
        app.buttons["connectContact"].tap()
        driver.type("8.8.8.8", into: app.textFields["peerAddress"])
        app.buttons["connect"].tap()
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["error"].label.contains("local address"))
        app.buttons["cancel"].tap()
        driver.openSettings("transportsTitle")
        app.switches["localConnection"].tap()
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
        XCTAssertTrue(driver.pinEntry.waitForExistence(timeout: 10))
        XCTAssertFalse(driver.chat("Bora").exists)
        driver.enterPin()
        XCTAssertTrue(driver.chat("Bora").waitForExistence(timeout: 20))
    }

    private func verifyAndRename() {
        driver.chat("Bora").tap()
        app.buttons["contactInfo"].tap()
        XCTAssertTrue(app.staticTexts["safetyNumber"].waitForExistence(timeout: 5))
        XCTAssertNotNil(app.buttons["contactStadeID"].label.range(of: "STADE(-[0-9A-Z]{4}){3}", options: .regularExpression))
        app.buttons["verify"].tap()
        XCTAssertTrue(app.staticTexts["Verified"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["scanStadeID"].exists)
        app.buttons["rename"].tap()
        driver.type(" Work", into: app.textFields["newName"])
        driver.confirm("Save")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "identifier == 'profileName' AND label == 'Bora Work'")).firstMatch
            .waitForExistence(timeout: 5))
        driver.openChats()
        XCTAssertTrue(driver.chat("Bora Work").waitForExistence(timeout: 5))
    }

    private func changeAutoLock() {
        driver.openSettings("securityTitle")
        app.buttons["settingsAutoLock"].tap()
        app.buttons.matching(identifier: "5 minutes").firstMatch.tap()
        XCTAssertTrue(app.buttons["settingsAutoLock"].label.contains("5 minutes"))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["settingsAutoLock"].waitForExistence(timeout: 10))
        XCTAssertFalse(driver.pinEntry.exists)
    }

    private func deleteContact() {
        driver.openChats()
        driver.chat("Bora Work").tap()
        app.buttons["deleteChat"].tap()
        driver.confirm("Delete")
        XCTAssertTrue(driver.element("noContacts").waitForExistence(timeout: 10))
        XCTAssertFalse(driver.chat("Bora Work").exists)
    }

    private func openLicences() {
        driver.openSettings("settingsAbout")
        driver.reveal(app.buttons["licenses"])
        app.buttons["licenses"].tap()
        let core = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Stade Core'")).firstMatch
        XCTAssertTrue(core.waitForExistence(timeout: 10))
        core.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'GNU GENERAL PUBLIC LICENSE'")).firstMatch
            .waitForExistence(timeout: 10))
    }

    private func wipe() {
        driver.openSettings()
        driver.reveal(app.buttons["wipe"])
        app.buttons["wipe"].tap()
        driver.confirm("Delete and sign out")
        XCTAssertTrue(app.textFields["nickname"].waitForExistence(timeout: 15))
    }
}

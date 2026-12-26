import XCTest

@MainActor
final class SharingTests: XCTestCase {
    private let driver = StadeDriver()
    private var app: XCUIApplication { driver.app }

    override func setUp() async throws { continueAfterFailure = false }

    func testInviteButtons() throws {
        driver.startFresh("en")
        driver.createIdentity("Synthetic")
        app.buttons["addFirstContact"].tap()
        XCTAssertTrue(app.buttons["shareInvite"].waitForExistence(timeout: 10))
        driver.reveal(app.buttons["shareInvite"])
        app.buttons["shareInvite"].tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 20))
        capture("en-light-share-sheet")
        app.swipeDown(velocity: .fast)
        if sheet.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap() }
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
        driver.reveal(app.buttons["importInvite"])
        XCTAssertTrue(app.buttons["Paste"].exists)
        app.buttons["importInvite"].tap()
        XCTAssertTrue(app.buttons["Cancel"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.buttons["acceptInvite"].waitForExistence(timeout: 10))
    }

    func testChangePinAndInviteWindow() throws {
        driver.startFresh("en")
        driver.createIdentity("Synthetic")
        driver.tab(2)
        driver.reveal(app.buttons["changePin"])
        app.buttons["changePin"].tap()
        XCTAssertTrue(app.navigationBars["Current PIN"].waitForExistence(timeout: 5))
        driver.enterPin(wrong: true)
        XCTAssertTrue(app.navigationBars["New PIN"].waitForExistence(timeout: 5))
        driver.enterDuressPin()
        XCTAssertTrue(app.navigationBars["Confirm PIN"].waitForExistence(timeout: 5))
        driver.enterDuressPin()
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.navigationBars["Current PIN"].exists)
        driver.enterPin()
        XCTAssertTrue(app.navigationBars["New PIN"].waitForExistence(timeout: 5))
        driver.enterDuressPin()
        XCTAssertTrue(app.navigationBars["Confirm PIN"].waitForExistence(timeout: 5))
        driver.enterDuressPin()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 20))
        driver.reveal(app.switches["localConnection"])
        app.switches["localConnection"].switches.firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'On'")).firstMatch.waitForExistence(timeout: 10))
        driver.tab(1)
        let window = app.switches["inviteWindow"]
        driver.reveal(window)
        XCTAssertEqual(window.value as? String, "0")
        window.switches.firstMatch.tap()
        XCTAssertTrue(app.switches.matching(NSPredicate(format: "identifier == 'inviteWindow' AND value == '1'")).firstMatch
            .waitForExistence(timeout: 10))
        window.switches.firstMatch.tap()
        XCTAssertTrue(app.switches.matching(NSPredicate(format: "identifier == 'inviteWindow' AND value == '0'")).firstMatch
            .waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        driver.enterPin()
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 20))
        driver.enterDuressPin()
        XCTAssertTrue(app.buttons["lockNow"].waitForExistence(timeout: 20))
    }

    func testPhotoAndBackup() throws {
        driver.startFresh("en")
        driver.createIdentity("Synthetic")
        try driver.openInvitation(from: "Bora")
        driver.tab(0)
        driver.chat("Bora").tap()
        driver.choosePhoto()
        driver.type("A synthetic caption", into: driver.element("composer"))
        capture("en-light-photo-draft")
        app.buttons["send"].tap()
        let photo = driver.message("Photo")
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        XCTAssertTrue(photo.label.contains("A synthetic caption"), photo.label)
        XCTAssertFalse(driver.element("photoDraft").exists)
        capture("en-light-photo-message")
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.3)).tap()
        XCTAssertTrue(app.buttons["closePhoto"].waitForExistence(timeout: 10))
        capture("en-light-photo-full")
        app.buttons["closePhoto"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let name = exportBackup()
        driver.reveal(app.buttons["wipe"])
        app.buttons["wipe"].tap()
        app.alerts.buttons["Erase everything"].tap()
        XCTAssertTrue(app.textFields["nickname"].waitForExistence(timeout: 15))
        restoreBackup(name)
        XCTAssertTrue(driver.chat("Bora").waitForExistence(timeout: 30))
        XCTAssertTrue(driver.chat("Bora").label.contains("A synthetic caption"))
        driver.chat("Bora").tap()
        XCTAssertTrue(driver.message("A synthetic caption").waitForExistence(timeout: 10))
    }

    private func exportBackup() -> String {
        driver.tab(2)
        driver.reveal(app.buttons["backup"])
        app.buttons["backup"].tap()
        capture("en-light-backup")
        typePassphrase(into: "backupPassphrase")
        typePassphrase(into: "backupPassphraseRepeat")
        driver.reveal(app.buttons["continue"])
        app.buttons["continue"].tap()
        driver.enterPin()
        let save = app.buttons.matching(NSPredicate(format: "label == 'Save' AND enabled == true")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 40))
        Thread.sleep(forTimeInterval: 2)
        capture("en-light-backup-file")
        save.tap()
        if app.buttons["Replace"].firstMatch.waitForExistence(timeout: 3) { app.buttons["Replace"].firstMatch.tap() }
        XCTAssertTrue(app.buttons["backupDone"].waitForExistence(timeout: 20))
        app.buttons["backupDone"].tap()
        return "Stade-"
    }

    private func restoreBackup(_ name: String) {
        app.buttons["restore"].tap()
        let file = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 20))
        file.tap()
        if app.buttons["Open"].firstMatch.waitForExistence(timeout: 3) { app.buttons["Open"].firstMatch.tap() }
        XCTAssertTrue(app.secureTextFields["backupPassphrase"].waitForExistence(timeout: 20))
        capture("en-light-restore")
        typePassphrase(into: "backupPassphrase")
        driver.reveal(app.buttons["continue"])
        app.buttons["continue"].tap()
        driver.enterPin()
        XCTAssertTrue(app.staticTexts["Confirm PIN"].waitForExistence(timeout: 20))
        driver.enterPin()
    }

    private func typePassphrase(into identifier: String) {
        driver.type("synthetic words", into: app.secureTextFields[identifier])
        app.typeText("\n")
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "stade-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

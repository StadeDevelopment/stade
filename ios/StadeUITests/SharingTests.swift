import XCTest

@MainActor
final class SharingTests: XCTestCase {
    private let driver = StadeDriver()
    private var app: XCUIApplication { driver.app }

    override func setUp() async throws { continueAfterFailure = false }

    func testInviteButtons() throws {
        driver.startFresh("en")
        driver.createIdentity("Synthetic")
        driver.openAddContact()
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
        driver.openSettings("securityTitle")
        app.buttons["changePin"].tap()
        XCTAssertTrue(driver.title("Enter current PIN").waitForExistence(timeout: 5))
        driver.enterPin(wrong: true)
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 20))
        XCTAssertTrue(driver.title("Enter current PIN").exists)
        driver.enterPin()
        XCTAssertTrue(driver.title("Set new PIN").waitForExistence(timeout: 5))
        driver.enterDuressPin()
        XCTAssertTrue(driver.title("Confirm PIN").waitForExistence(timeout: 5))
        driver.confirmDuressPin()
        XCTAssertTrue(app.buttons["changePin"].waitForExistence(timeout: 20))
        driver.openSettings("transportsTitle")
        app.switches["localConnection"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'running'")).firstMatch.waitForExistence(timeout: 10))
        driver.openAddContact()
        XCTAssertTrue(app.staticTexts["inviteWindow"].label.contains("Your invite is closed"))
        app.buttons["copyInvite"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "identifier == 'inviteWindow' AND label BEGINSWITH 'Invite open'")).firstMatch
            .waitForExistence(timeout: 10))
        app.buttons["closeInviteWindow"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "identifier == 'inviteWindow' AND label CONTAINS 'is closed'")).firstMatch
            .waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        driver.enterPin()
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 20))
        driver.enterDuressPin()
        XCTAssertTrue(app.buttons["openSettings"].waitForExistence(timeout: 20))
    }

    func testPhotoAndBackup() throws {
        driver.startFresh("en")
        driver.createIdentity("Synthetic")
        try driver.openInvitation(from: "Bora")
        driver.openChats()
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
        let name = exportBackup()
        driver.reveal(app.buttons["wipe"])
        app.buttons["wipe"].tap()
        driver.confirm("Delete and sign out")
        XCTAssertTrue(app.textFields["nickname"].waitForExistence(timeout: 15))
        restoreBackup(name)
        XCTAssertTrue(driver.chat("Bora").waitForExistence(timeout: 30))
        XCTAssertTrue(driver.chat("Bora").label.contains("A synthetic caption"))
        driver.chat("Bora").tap()
        XCTAssertTrue(driver.message("A synthetic caption").waitForExistence(timeout: 10))
    }

    private func exportBackup() -> String {
        driver.openSettings()
        driver.reveal(app.buttons["backup"])
        app.buttons["backup"].tap()
        XCTAssertTrue(app.buttons["backupContinue"].waitForExistence(timeout: 5))
        app.buttons["backupContinue"].tap()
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
        driver.confirmPin()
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

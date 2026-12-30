import XCTest

@MainActor
final class AccessibilityTests: XCTestCase {
    private let driver = StadeDriver()
    private var app: XCUIApplication { driver.app }
    private var findings = [String]()
    private static let checks: XCUIAccessibilityAuditType = [
        .sufficientElementDescription, .hitRegion, .trait, .elementDetection, .textClipped
    ]

    override func setUp() async throws { continueAfterFailure = true }

    func testEveryScreenPassesTheAudit() throws {
        driver.startFresh("en")
        try audit("nickname")
        driver.type("Synthetic", into: app.textFields["nickname"])
        app.buttons["continue"].tap()
        XCTAssertTrue(driver.pinEntry.waitForExistence(timeout: 5))
        try audit("new PIN")
        driver.enterPin()
        XCTAssertTrue(driver.title("Confirm PIN").waitForExistence(timeout: 5))
        driver.confirmPin()
        driver.answerNotificationQuestion()
        XCTAssertTrue(app.buttons["skipOfficialStadium"].waitForExistence(timeout: 30))
        try audit("official Stadium")
        app.buttons["skipOfficialStadium"].tap()
        XCTAssertTrue(app.buttons["openSettings"].waitForExistence(timeout: 30))
        try audit("empty chats")
        try driver.openInvitation(from: "Bora")
        driver.openAddContact()
        try audit("add contact")
        driver.openChats()
        driver.chat("Bora").tap()
        try audit("empty conversation")
        driver.type("Synthetic", into: driver.element("composer"))
        app.buttons["send"].tap()
        XCTAssertTrue(driver.element("message").waitForExistence(timeout: 5))
        try audit("sent message")
        driver.element("message").doubleTap()
        try audit("reaction", reactions: 1)
        driver.pullUp()
        XCTAssertTrue(app.buttons["1 hour"].waitForExistence(timeout: 5))
        try audit("vanishing duration", reactions: 1)
        app.buttons["1 hour"].tap()
        XCTAssertTrue(driver.element("vanishBanner").waitForExistence(timeout: 5))
        try audit("vanishing conversation", reactions: 1)
        app.buttons["contactInfo"].tap()
        XCTAssertTrue(app.staticTexts["safetyNumber"].waitForExistence(timeout: 5))
        try audit("contact")
        driver.openChats()
        try audit("chats")
        driver.chat("Bora").press(forDuration: 1)
        XCTAssertTrue(app.buttons["viewProfile"].waitForExistence(timeout: 5))
        try audit("contact actions")
        app.buttons["viewProfile"].tap()
        for section in ["settingsTheme", "settingsLanguage", "transportsTitle", "securityTitle", "settingsAbout",
                        "starredMessagesTitle", "archiveSettingsTitle"] {
            driver.openSettings(section)
            try audit(section)
        }
        driver.openSettings()
        try audit("settings")
        driver.reveal(app.buttons["backup"])
        app.buttons["backup"].tap()
        XCTAssertTrue(app.buttons["backupContinue"].waitForExistence(timeout: 5))
        try audit("backup contents")
        app.buttons["backupContinue"].tap()
        XCTAssertTrue(app.secureTextFields["backupPassphrase"].waitForExistence(timeout: 5))
        try audit("backup")
        app.buttons["cancel"].tap()
        driver.reveal(app.buttons["wipe"])
        try audit("settings end")
        app.terminate()
        app.launch()
        XCTAssertTrue(driver.pinEntry.waitForExistence(timeout: 15))
        try audit("lock")
        XCTAssertEqual(findings, [])
    }

    private func audit(_ screen: String, reactions: Int = 0) throws {
        var emojiLeft = reactions
        Thread.sleep(forTimeInterval: 1)
        try app.performAccessibilityAudit(for: Self.checks) { issue in
            let element = issue.element.map { "\($0.elementType.rawValue) \($0.identifier) \($0.label.prefix(40)) \($0.frame)" } ?? "unknown"
            if issue.auditType == .textClipped, emojiLeft > 0, issue.element?.label ?? "❤️" == "❤️" {
                emojiLeft -= 1
                return true
            }
            self.findings.append("\(screen): \(issue.compactDescription) \(issue.detailedDescription) [\(element)]")
            return true
        }
    }
}

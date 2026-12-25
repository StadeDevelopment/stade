import XCTest

@MainActor
final class ScreenshotTests: XCTestCase {
    private let driver = StadeDriver()
    private var app: XCUIApplication { driver.app }

    override func setUp() async throws { continueAfterFailure = false }

    func testMainScreens() throws {
        driver.startFresh("tr")
        capture("tr-light-onboarding")
        driver.launch("en", theme: "dark")
        XCTAssertTrue(app.textFields["nickname"].waitForExistence(timeout: 15))
        capture("en-dark-onboarding")
        driver.launch("tr")
        driver.createIdentity("Sentetik")
        capture("tr-light-empty")
        for (name, text) in [("Deniz", "Yarın görüşelim mi?"), ("Bora", "Sentetik bir deneme mesajı"), ("Ayşe", "Merhaba!")] {
            try driver.openInvitation(from: name)
            driver.tab(0)
            driver.chat(name).tap()
            driver.type(text, into: driver.element("composer"))
            app.buttons["send"].tap()
            XCTAssertTrue(driver.element("message").waitForExistence(timeout: 5))
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        for language in ["tr", "en"] {
            for theme in ["light", "dark"] {
                driver.launch(language, theme: theme)
                tour(language + "-" + theme + "-")
            }
        }
        driver.launch("tr", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        tour("tr-large-text-")
        driver.reveal(app.buttons["wipe"])
        app.buttons["wipe"].tap()
        app.alerts.buttons["Her şeyi sil"].tap()
        XCTAssertTrue(app.textFields["nickname"].waitForExistence(timeout: 15))
    }

    private func tour(_ prefix: String) {
        XCTAssertTrue(app.buttons["submitPin"].waitForExistence(timeout: 15))
        capture(prefix + "lock")
        driver.enterPin()
        XCTAssertTrue(driver.chat("Bora").waitForExistence(timeout: 20))
        capture(prefix + "chats")
        driver.reveal(driver.chat("Bora"))
        driver.chat("Bora").tap()
        XCTAssertTrue(driver.element("message").waitForExistence(timeout: 5))
        capture(prefix + "conversation")
        app.buttons["contactInfo"].tap()
        XCTAssertTrue(app.staticTexts["safetyNumber"].waitForExistence(timeout: 5))
        capture(prefix + "contact")
        app.buttons["close"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        driver.tab(1)
        capture(prefix + "identity")
        driver.reveal(app.buttons["acceptInvite"])
        capture(prefix + "invite")
        driver.tab(2)
        capture(prefix + "settings")
        driver.reveal(app.buttons["wipe"])
        capture(prefix + "about")
    }

    private func capture(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "stade-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

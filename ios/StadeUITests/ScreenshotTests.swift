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
            driver.openChats()
            driver.chat(name).tap()
            driver.type(text, into: driver.element("composer"))
            app.buttons["send"].tap()
            XCTAssertTrue(driver.element("message").waitForExistence(timeout: 5))
            if name == "Bora" { enrichConversation() }
            driver.back()
        }
        for language in ["tr", "en"] {
            for theme in ["light", "dark"] {
                driver.launch(language, theme: theme)
                tour(language + "-" + theme + "-")
            }
        }
        driver.launch("tr")
        captureLocalConnection()
        driver.launch("tr", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        tour("tr-large-text-")
        driver.reveal(app.buttons["wipe"])
        app.buttons["wipe"].tap()
        driver.confirm("Sil ve çıkış yap")
        XCTAssertTrue(app.textFields["nickname"].waitForExistence(timeout: 15))
    }

    private func enrichConversation() {
        driver.element("message").doubleTap()
        driver.element("message").press(forDuration: 1)
        XCTAssertTrue(app.buttons["copyMessage"].waitForExistence(timeout: 5))
        capture("tr-light-message-menu")
        app.buttons["cancelSelection"].tap()
        driver.swipeToReply(driver.element("message"))
        XCTAssertTrue(driver.element("replyBanner").waitForExistence(timeout: 5))
        driver.type("Sentetik bir yanıt", into: driver.element("composer"))
        capture("tr-light-replying")
        app.buttons["send"].tap()
        driver.pullUp()
        XCTAssertTrue(app.buttons["1 saat"].waitForExistence(timeout: 5))
        capture("tr-light-vanish-menu")
        app.buttons["1 saat"].tap()
        XCTAssertTrue(driver.element("vanishBanner").waitForExistence(timeout: 5))
        driver.type("Süreli sentetik mesaj", into: driver.element("composer"))
        app.buttons["send"].tap()
        XCTAssertTrue(driver.message("Süreli sentetik mesaj").waitForExistence(timeout: 5))
    }

    private func captureLocalConnection() {
        driver.enterPin()
        XCTAssertTrue(driver.chat("Bora").waitForExistence(timeout: 20))
        driver.openSettings("transportsTitle")
        app.switches["localConnection"].tap()
        driver.openChats()
        XCTAssertTrue(driver.chat("Bora").waitForExistence(timeout: 10))
        capture("tr-light-local-chats")
        driver.chat("Bora").tap()
        app.buttons["contactInfo"].tap()
        driver.reveal(app.buttons["connectContact"])
        app.buttons["connectContact"].tap()
        XCTAssertTrue(app.textFields["peerAddress"].waitForExistence(timeout: 5))
        capture("tr-light-local-connect")
        app.buttons["cancel"].tap()
        driver.openSettings("transportsTitle")
        app.switches["localConnection"].tap()
    }

    private func tour(_ prefix: String) {
        XCTAssertTrue(driver.pinEntry.waitForExistence(timeout: 15))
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
        driver.openAddContact()
        capture(prefix + "identity")
        driver.reveal(app.buttons["acceptInvite"])
        capture(prefix + "invite")
        for (section, name) in [
            ("settingsTheme", "theme"), ("settingsLanguage", "language"), ("transportsTitle", "connection"),
            ("securityTitle", "security"), ("settingsAbout", "about")
        ] {
            driver.openSettings(section)
            capture(prefix + name)
        }
        driver.openSettings()
        capture(prefix + "settings")
        driver.reveal(app.buttons["wipe"])
        capture(prefix + "settings-end")
    }

    private func capture(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "stade-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

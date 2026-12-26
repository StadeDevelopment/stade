import XCTest

@MainActor
final class OriginalDesignTests: XCTestCase {
    private let driver = StadeDriver()
    private var app: XCUIApplication { driver.app }

    override func setUp() async throws { continueAfterFailure = false }

    func testScreensLikeTheOriginalPictures() throws {
        driver.startFresh("tr")
        driver.createIdentity("Deniz")
        for (name, texts) in [
            ("Arda", ["Hafta sonu yine gidelim"]), ("Defne", ["Harika, teşekkürler!"]), ("Kerem", ["Bir kişi eksiğiz"]),
            ("Mira", ["Bitti, son sayfaya iki grafik ekledim", "Tabii, arada sunucu yok, doğrudan sana gelir", "Olur, 12.30'da oradayım"])
        ] {
            try driver.openInvitation(from: name)
            driver.openChats()
            driver.chat(name).tap()
            for text in texts {
                driver.type(text, into: driver.element("composer"))
                app.buttons["send"].tap()
                XCTAssertTrue(driver.message(text).waitForExistence(timeout: 5))
            }
            if name == "Mira" {
                app.buttons["contactInfo"].tap()
                XCTAssertTrue(app.buttons["verify"].waitForExistence(timeout: 5))
                app.buttons["verify"].tap()
                XCTAssertTrue(app.staticTexts["Doğrulandı"].waitForExistence(timeout: 5))
            }
            driver.openChats()
        }
        for theme in ["dark", "light"] {
            driver.launch("tr", theme: theme, extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXL"])
            XCTAssertTrue(driver.pinEntry.waitForExistence(timeout: 15))
            capture("07-lock-" + theme)
            driver.enterPin()
            XCTAssertTrue(driver.chat("Mira").waitForExistence(timeout: 20))
            capture("01-home-" + theme)
            driver.chat("Mira").tap()
            XCTAssertTrue(driver.element("message").waitForExistence(timeout: 5))
            capture("02-chat-" + theme)
            app.buttons["contactInfo"].tap()
            XCTAssertTrue(app.buttons["verify"].waitForExistence(timeout: 5))
            capture("08-profile-" + theme)
            driver.openAddContact()
            capture("06-add-" + theme)
            for (section, name) in [
                ("settingsTheme", "09-theme"), ("transportsTitle", "10-transports"), ("securityTitle", "11-security"), ("settingsAbout", "12-about")
            ] {
                driver.openSettings(section)
                capture(name + "-" + theme)
            }
            driver.openSettings()
            capture("05-settings-" + theme)
        }
    }

    private func capture(_ name: String) {
        Thread.sleep(forTimeInterval: 1)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "stade-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

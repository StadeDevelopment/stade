import XCTest

@MainActor
final class TwoPanelTests: XCTestCase {
    private let driver = StadeDriver()
    private var app: XCUIApplication { driver.app }

    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "The two panels need an iPad")
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() async throws { XCUIDevice.shared.orientation = .portrait }

    func testListAndConversationStandSideBySide() throws {
        driver.startFresh("tr")
        driver.createIdentity("Deniz")
        XCTAssertTrue(driver.element("emptyPanel").exists)
        XCTAssertTrue(app.buttons["addFirstContact"].exists)
        for name in ["Arda", "Mira"] {
            try driver.openInvitation(from: name)
            driver.chat(name).tap()
            XCTAssertTrue(app.buttons["contactInfo"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["back"].exists)
            driver.type("Olur, 12.30'da oradayım", into: driver.element("composer"))
            app.buttons["send"].tap()
            XCTAssertTrue(driver.message("Olur").waitForExistence(timeout: 5))
        }
        for theme in ["dark", "light"] {
            driver.launch("tr", theme: theme)
            driver.enterPin()
            XCTAssertTrue(driver.chat("Mira").waitForExistence(timeout: 20))
            for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
                XCUIDevice.shared.orientation = orientation
                let name = theme + (orientation == .portrait ? "-portrait" : "-landscape")
                driver.chat("Mira").tap()
                XCTAssertTrue(app.buttons["contactInfo"].waitForExistence(timeout: 5))
                XCTAssertTrue(driver.chat("Arda").exists)
                capture("ipad-chat-" + name)
                app.buttons["openSettings"].tap()
                XCTAssertTrue(app.buttons["copyFingerprint"].waitForExistence(timeout: 5))
                XCTAssertTrue(driver.chat("Mira").exists)
                capture("ipad-settings-" + name)
                app.buttons["create"].tap()
                XCTAssertTrue(app.buttons["createContact"].waitForExistence(timeout: 5))
                app.buttons["createContact"].tap()
                XCTAssertTrue(app.buttons["closeModal"].waitForExistence(timeout: 5))
                XCTAssertTrue(app.buttons["shareInvite"].exists)
                capture("ipad-add-" + name)
                app.buttons["closeModal"].tap()
                XCTAssertTrue(app.buttons["closeModal"].waitForNonExistence(timeout: 5))
                driver.back()
                XCTAssertTrue(driver.element("emptyPanel").waitForExistence(timeout: 5))
                capture("ipad-home-" + name)
            }
            driver.chat("Mira").tap()
            XCTAssertTrue(app.buttons["contactInfo"].waitForExistence(timeout: 5))
            XCUIDevice.shared.orientation = .portrait
            XCTAssertTrue(app.buttons["contactInfo"].waitForExistence(timeout: 5))
            XCTAssertTrue(driver.message("Olur").exists)
        }
    }

    private func capture(_ name: String) {
        Thread.sleep(forTimeInterval: 1.5)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "stade-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

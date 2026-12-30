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
        for (kind, field, name, confirmation, title) in [
            ("createGroup", "groupName", "Hafta sonu", "confirmCreateGroup", "groupMembers"),
            ("createStadium", "stadiumName", "Mahalle Kütüphanesi", "confirmCreateStadium", "stadiumInfo")
        ] {
            app.buttons["create"].tap()
            XCTAssertTrue(app.buttons[kind].waitForExistence(timeout: 5))
            app.buttons[kind].tap()
            driver.type(name, into: app.textFields[field])
            if kind == "createGroup" { app.buttons.matching(identifier: "contactChoice").element(boundBy: 0).tap() }
            app.buttons[confirmation].tap()
            XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["closeModal"].exists)
            XCTAssertTrue(app.buttons["back"].exists)
            driver.type("Sentetik duyuru", into: driver.element("composer"))
            app.buttons["send"].tap()
            XCTAssertTrue(driver.message("Sentetik duyuru").waitForExistence(timeout: 5))
            XCTAssertTrue(room(name).exists)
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
                for (room, title) in [("Hafta sonu", "groupMembers"), ("Mahalle", "stadiumInfo")] {
                    self.room(room).tap()
                    XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 5))
                    capture("ipad-" + (title == "stadiumInfo" ? "stadium-" : "group-") + name)
                }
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

    func testAnInvitationReplacesRadarAndAnOpenCard() throws {
        driver.startFresh("tr")
        driver.createIdentity("Deniz")
        app.buttons["create"].tap()
        XCTAssertTrue(app.buttons["openRadar"].waitForExistence(timeout: 5))
        app.buttons["openRadar"].tap()
        XCTAssertTrue(app.buttons["radarStart"].waitForExistence(timeout: 5))
        app.buttons["radarStart"].tap()
        XCTAssertTrue(app.buttons["radarSettings"].waitForExistence(timeout: 5))
        capture("ipad-radar")
        try driver.openInvitation(from: "Arda")
        XCTAssertFalse(app.buttons["radarSettings"].exists)
        app.buttons["create"].tap()
        XCTAssertTrue(app.buttons["createGroup"].waitForExistence(timeout: 5))
        app.buttons["createGroup"].tap()
        XCTAssertTrue(app.buttons["closeModal"].waitForExistence(timeout: 5))
        try driver.openInvitation(from: "Mira")
        XCTAssertFalse(app.buttons["closeModal"].exists)
    }

    private func room(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'room' AND label BEGINSWITH %@", name)).firstMatch
    }

    private func capture(_ name: String) {
        Thread.sleep(forTimeInterval: 1.5)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "stade-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

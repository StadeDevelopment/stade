import XCTest

@MainActor
final class ChatJourneyTests: XCTestCase {
    private let driver = StadeDriver()
    private var app: XCUIApplication { driver.app }

    override func setUp() async throws { continueAfterFailure = false }

    private func say(_ text: String) {
        driver.type(text, into: driver.element("composer"))
        app.buttons["send"].tap()
        XCTAssertTrue(driver.message(text).waitForExistence(timeout: 5))
    }

    private func tap(_ button: String) {
        XCTAssertTrue(app.buttons[button].waitForExistence(timeout: 5), button)
        app.buttons[button].tap()
    }

    private func hold(_ name: String, thenTap action: String) {
        driver.chat(name).press(forDuration: 0.8)
        tap(action)
        XCTAssertTrue(app.buttons[action].waitForNonExistence(timeout: 5))
    }

    private func toggleChoice(of name: String) {
        driver.chat(name).coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
    }

    func testMessagesAreFoundStarredPinnedAndDeleted() throws {
        driver.startFresh("en")
        driver.createIdentity("Alice")
        try driver.openInvitation(from: "Bob")
        driver.chat("Bob").tap()
        for text in ["Synthetic one", "Synthetic two", "Synthetic three"] { say(text) }
        driver.message("Synthetic one").press(forDuration: 0.6)
        tap("starMessages")
        driver.message("Synthetic two").press(forDuration: 0.6)
        tap("pinMessages")
        XCTAssertTrue(driver.element("pinnedBanner").waitForExistence(timeout: 5))
        tap("searchChat")
        driver.type("three", into: app.textFields["searchInChat"])
        XCTAssertTrue(driver.element("searchCount").waitForExistence(timeout: 5))
        tap("closeChatSearch")
        driver.message("Synthetic three").press(forDuration: 0.6)
        tap("deleteMessages")
        driver.confirm("Delete")
        XCTAssertTrue(driver.message("Synthetic three").waitForNonExistence(timeout: 5))
        tap("openStickers")
        tap("openStickers")
        driver.type("Draft", into: driver.element("composer"))
        driver.openChats()
        driver.chat("Bob").tap()
        XCTAssertTrue(driver.element("composer").waitForExistence(timeout: 5))
        XCTAssertEqual(driver.element("composer").value as? String, "Draft")
        driver.openChats()
        tap("search")
        driver.type("synthetic", into: app.textFields["searchField"])
        let match = driver.element("messageMatch")
        XCTAssertTrue(match.waitForExistence(timeout: 5))
        match.tap()
        XCTAssertTrue(driver.message("Synthetic one").waitForExistence(timeout: 5))
        driver.back()
        XCTAssertTrue(app.textFields["searchField"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["searchField"].value as? String, "synthetic")
        tap("closeSearch")
        driver.openSettings("starredMessagesTitle")
        let starred = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Synthetic one'")).firstMatch
        XCTAssertTrue(starred.waitForExistence(timeout: 5))
        starred.tap()
        XCTAssertTrue(driver.message("Synthetic one").waitForExistence(timeout: 5))
    }

    func testTheListIsPinnedMutedArchivedAndSelected() throws {
        driver.startFresh("en")
        driver.createIdentity("Alice")
        for name in ["Bob", "Carol", "Dave"] { try driver.openInvitation(from: name) }
        hold("Bob", thenTap: "pinChat")
        XCTAssertLessThan(driver.chat("Bob").frame.minY, driver.chat("Dave").frame.minY)
        hold("Carol", thenTap: "archiveChat")
        XCTAssertTrue(driver.chat("Carol").waitForNonExistence(timeout: 5))
        for name in ["Bob", "Dave"] { toggleChoice(of: name) }
        XCTAssertTrue(app.staticTexts["2 selected"].waitForExistence(timeout: 5))
        tap("archiveChats")
        XCTAssertTrue(driver.chat("Bob").waitForNonExistence(timeout: 5))
        tap("openArchive")
        for name in ["Bob", "Carol", "Dave"] { XCTAssertTrue(driver.chat(name).waitForExistence(timeout: 5)) }
        tap("archiveMenu")
        tap("archiveSettings")
        XCTAssertTrue(app.switches["keepsArchived"].waitForExistence(timeout: 5))
        driver.back()
        toggleChoice(of: "Carol")
        tap("removeChats")
        driver.confirm("Delete")
        XCTAssertTrue(driver.chat("Carol").waitForNonExistence(timeout: 5))
        XCTAssertTrue(driver.chat("Bob").exists)
    }

    func testMyProfileKeepsItsStatus() {
        driver.startFresh("en")
        driver.createIdentity("Alice")
        tap("openProfile")
        XCTAssertTrue(app.buttons["saveProfile"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["saveProfile"].isEnabled)
        app.buttons["Do not disturb"].tap()
        tap("saveProfile")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["saveProfile"].waitForNonExistence(timeout: 5))
        driver.launch("en")
        driver.enterPin()
        tap("openProfile")
        XCTAssertTrue(app.buttons["saveProfile"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Do not disturb"].isSelected)
    }
}

import XCTest

@MainActor
final class RoomJourneyTests: XCTestCase {
    private let driver = StadeDriver()
    private var app: XCUIApplication { driver.app }

    override func setUp() async throws { continueAfterFailure = false }

    private func create(_ kind: String) {
        driver.openChats()
        app.buttons["create"].tap()
        XCTAssertTrue(app.buttons[kind].waitForExistence(timeout: 5))
        app.buttons[kind].tap()
    }

    private func say(_ text: String) {
        driver.type(text, into: driver.element("composer"))
        app.buttons["send"].tap()
        XCTAssertTrue(driver.message(text).waitForExistence(timeout: 5))
    }

    private func choose(_ item: String) {
        app.buttons["groupMenu"].tap()
        XCTAssertTrue(app.buttons[item].waitForExistence(timeout: 5))
        app.buttons[item].tap()
    }

    func testAGroupFromStartToEnd() throws {
        driver.startFresh("en")
        driver.createIdentity("Alice")
        for name in ["Bob", "Carol"] { try driver.openInvitation(from: name) }
        create("createGroup")
        XCTAssertTrue(app.buttons["confirmCreateGroup"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["confirmCreateGroup"].isEnabled)
        driver.type("Weekend", into: app.textFields["groupName"])
        app.buttons.matching(identifier: "contactChoice").element(boundBy: 0).tap()
        app.buttons["confirmCreateGroup"].tap()
        XCTAssertTrue(app.buttons["groupMembers"].waitForExistence(timeout: 10))
        say("Synthetic one")
        say("Synthetic two")
        driver.message("Synthetic one").doubleTap()
        XCTAssertTrue(driver.message("❤️").waitForExistence(timeout: 5))
        driver.swipeToReply(driver.message("Synthetic two"))
        XCTAssertTrue(driver.element("replyBanner").waitForExistence(timeout: 5))
        say("Synthetic answer")
        XCTAssertFalse(driver.element("replyBanner").exists)

        driver.message("Synthetic one").press(forDuration: 0.6)
        XCTAssertTrue(app.buttons["pinMessages"].waitForExistence(timeout: 5))
        app.buttons["pinMessages"].tap()
        XCTAssertTrue(driver.element("pinnedBanner").waitForExistence(timeout: 5))
        app.buttons["openSearch"].tap()
        driver.type("two", into: app.textFields["searchInChat"])
        XCTAssertTrue(driver.element("searchCount").waitForExistence(timeout: 5))
        app.buttons["closeChatSearch"].tap()
        driver.message("Synthetic answer").press(forDuration: 0.6)
        XCTAssertTrue(app.buttons["deleteMessages"].waitForExistence(timeout: 5))
        app.buttons["deleteMessages"].tap()
        driver.confirm("Delete")
        XCTAssertTrue(driver.message("Synthetic answer").waitForNonExistence(timeout: 5))

        app.buttons["groupMembers"].tap()
        XCTAssertTrue(app.staticTexts["Group members"].waitForExistence(timeout: 5))
        driver.back()
        choose("addMembers")
        XCTAssertTrue(app.buttons["contactChoice"].waitForExistence(timeout: 5))
        app.buttons["dialogCancel"].tap()
        XCTAssertTrue(app.buttons["contactChoice"].waitForNonExistence(timeout: 5))
        driver.type("Draft", into: driver.element("composer"))
        driver.openChats()
        XCTAssertTrue(driver.element("room").waitForExistence(timeout: 5))
        driver.element("room").tap()
        XCTAssertTrue(driver.element("composer").waitForExistence(timeout: 5))
        XCTAssertEqual(driver.element("composer").value as? String, "Draft")
        choose("leaveGroup")
        driver.confirm("Delete")
        XCTAssertTrue(app.buttons["openSettings"].waitForExistence(timeout: 5))
        XCTAssertFalse(driver.element("room").exists)
    }

    func testAStadiumFromStartToEnd() {
        driver.startFresh("en")
        driver.createIdentity("Alice")
        create("joinStadium")
        driver.type("Synthetic", into: driver.element("stadiumInvite"))
        app.buttons["confirmJoinStadium"].tap()
        XCTAssertTrue(driver.element("notice").waitForExistence(timeout: 5))
        let notice = driver.element("notice").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        notice.press(forDuration: 0.05, thenDragTo: notice.withOffset(CGVector(dx: 0, dy: 200)))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        create("createStadium")
        driver.type("Weekly", into: app.textFields["stadiumName"])
        app.buttons["confirmCreateStadium"].tap()
        XCTAssertTrue(app.buttons["stadiumInfo"].waitForExistence(timeout: 10))
        say("Synthetic post")
        app.buttons["stadiumInfo"].tap()
        XCTAssertTrue(app.buttons["stadiumInfo"].waitForNonExistence(timeout: 5))
        driver.back()
        XCTAssertTrue(driver.message("Synthetic post").waitForExistence(timeout: 5))
        driver.message("Synthetic post").press(forDuration: 0.6)
        XCTAssertTrue(app.buttons["deleteMessages"].waitForExistence(timeout: 5))
        app.buttons["deleteMessages"].tap()
        XCTAssertTrue(driver.message("Synthetic post").waitForNonExistence(timeout: 5))
        app.buttons["manageStadium"].tap()
        XCTAssertTrue(app.buttons["deleteStadium"].waitForExistence(timeout: 5))
        driver.reveal(app.buttons["deleteStadium"])
        app.buttons["deleteStadium"].tap()
        XCTAssertTrue(app.buttons["dialogConfirm"].waitForExistence(timeout: 5))
        app.buttons["dialogConfirm"].tap()
        XCTAssertTrue(app.buttons["openSettings"].waitForExistence(timeout: 10))
        XCTAssertFalse(driver.element("room").exists)
    }
}

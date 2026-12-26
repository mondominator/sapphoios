import XCTest

/// Somebody added a line to the wishlist: a tap on that in the bell opens the
/// wishlist, with the collections behind it.
final class WishlistNotificationTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testTapOpensTheWishlist() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestLibraryFixture"]
        app.launch()

        let bell = app.buttons["Notifications"].firstMatch
        XCTAssertTrue(bell.waitForExistence(timeout: 10), "bell not shown")
        bell.tap()

        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Sam added'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "notification not shown")
        XCTAssertFalse(row.label.contains("2026-12-26 10:00:00"), "the time is shown as the server writes it")
        row.tap()

        XCTAssertTrue(app.textFields["Add a book or author"].waitForExistence(timeout: 10), "wishlist not opened")
        XCTAssertTrue(app.staticTexts["Tin Harbour"].firstMatch.waitForExistence(timeout: 5), "line not shown")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Collections"].waitForExistence(timeout: 5), "collections not behind it")
    }
}

import XCTest

/// Apple's accessibility audit on the main screens, and what VoiceOver finds
/// there, with a made-up library (`UITestBookshelf`).
final class AccessibilityAuditTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
    }

    private func launch(textSize: String? = nil) {
        app = XCUIApplication()
        app.launchArguments = ["-uiTestBookshelf"]
        if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
        app.launch()
        XCTAssertTrue(app.buttons["Library"].firstMatch.waitForExistence(timeout: 15), "app did not start")
    }

    /// Fails on everything the audit finds except what it gets wrong here or
    /// what is meant to be so.
    private func audit(_ screen: String, file: StaticString = #filePath, line: UInt = #line) throws {
        // Contrast: measured wrongly over pictures and see-through layers.
        try app.performAccessibilityAudit(for: .all.subtracting(.contrast)) { issue in
            if self.isExpected(issue) { return true }
            print("AUDIT \(screen): \(issue.compactDescription) | \(issue.element?.debugDescription.prefix(300) ?? "no element")")
            return false
        }
    }

    private func isExpected(_ issue: XCUIAccessibilityAuditIssue) -> Bool {
        switch issue.auditType {
        case .dynamicType:
            // "Partially" is said of the system's own list footers too, and of
            // any text that moves when a row becomes a column. Text that does
            // not grow at all is still reported.
            return issue.compactDescription.contains("partially")
        case .textClipped:
            // One line in the mini player; VoiceOver says all of it, and so
            // does the full player. And a text field scrolls sideways.
            return issue.element?.label == "Chapter 9: The Storm Bell" || issue.element?.elementType == .textField
        case .elementDetection:
            // The running times: said by the position above them.
            return issue.element == nil
        default:
            return false
        }
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(element) not shown", file: file, line: line)
        element.tap()
    }

    private func button(startingWith text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    private func openBook() {
        tap(button(startingWith: "The Lantern Keeper, by Mara Ellison"))
        XCTAssertTrue(app.buttons["More options"].waitForExistence(timeout: 10), "book page not shown")
    }

    private func openPlayer() {
        tap(button(startingWith: "Now playing: The Lantern Keeper"))
        let minimize = app.buttons["Minimize player"].firstMatch
        let shown = expectation(for: NSPredicate(format: "exists == true AND isHittable == true"), evaluatedWith: minimize)
        wait(for: [shown], timeout: 10)
    }

    // MARK: - Audits

    func testHome() throws {
        launch()
        XCTAssertTrue(button(startingWith: "The Lantern Keeper").waitForExistence(timeout: 10))
        try audit("home")
    }

    func testLibrary() throws {
        launch()
        tap(app.buttons["Library"].firstMatch)
        XCTAssertTrue(app.buttons["Series, 2"].waitForExistence(timeout: 10))
        try audit("library")
    }

    func testBookDetail() throws {
        launch()
        openBook()
        try audit("book detail")
    }

    func testPlayer() throws {
        launch()
        openPlayer()
        try audit("player")
    }

    func testSearch() throws {
        launch()
        tap(app.buttons["Search"].firstMatch)
        let field = app.textFields.firstMatch
        tap(field)
        field.typeText("harbour\n") // closes the keyboard, which has findings of its own
        XCTAssertTrue(app.buttons["Harbour Lights, 3 books"].waitForExistence(timeout: 10))
        try audit("search")
    }

    func testProfileAndSettings() throws {
        launch()
        tap(app.buttons["User menu"].firstMatch)
        tap(app.buttons["Profile"].firstMatch)
        XCTAssertTrue(app.buttons["Change photo"].waitForExistence(timeout: 10))
        try audit("profile")

        let settings = app.buttons["Playback and Notifications"]
        for _ in 0..<6 where !(settings.exists && settings.isHittable) { app.swipeUp() }
        tap(settings)
        XCTAssertTrue(app.switches["Show Chapter Progress"].waitForExistence(timeout: 10))
        try audit("settings")
    }

    // MARK: - VoiceOver

    /// The player lies over the app without being a sheet: closed it must not
    /// be found, open nothing behind it may be.
    func testPlayerHidesWhatIsBehindIt() {
        launch()
        XCTAssertFalse(app.buttons["Minimize player"].exists, "the closed player can be reached")
        openPlayer()
        XCTAssertFalse(app.buttons["Library"].exists, "the tab bar behind the player can be reached")
        app.buttons["Minimize player"].tap()
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 10))
    }

    func testPlayerSaysPositionAndStates() {
        launch()
        openPlayer()
        let position = app.descendants(matching: .any)["Chapter position"].firstMatch
        XCTAssertEqual(position.value as? String, "12 minutes of 30 minutes")
        XCTAssertEqual(app.buttons["Play"].firstMatch.value as? String, "Paused")
        XCTAssertEqual(app.descendants(matching: .any)["Playback speed"].firstMatch.value as? String, "Normal")
        XCTAssertEqual(app.buttons["Sleep timer"].value as? String, "Off")
    }

    func testBookPageSaysTitleAndProgress() {
        launch()
        openBook()
        XCTAssertTrue(app.descendants(matching: .any)["The Lantern Keeper"].firstMatch.exists, "no title")
        XCTAssertEqual(app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH %@", "35% listened, 7 hours 48 minutes left")).count, 1)
        XCTAssertEqual(app.descendants(matching: .any)["Reading list"].firstMatch.value as? String, "On")
    }

    // MARK: - Largest text

    /// The controls stay on screen, one below the other, scrolling.
    func testPlayerWithLargestText() {
        launch(textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        openPlayer()
        let history = app.buttons["Listening history"].firstMatch
        for _ in 0..<8 where !(history.exists && history.isHittable) { app.swipeUp() }
        XCTAssertTrue(history.exists && history.isHittable, "the last control cannot be reached")
        XCTAssertGreaterThan(history.frame.minY, app.buttons["Sleep timer"].firstMatch.frame.maxY - 1)
    }
}

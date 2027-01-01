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
        for attempt in 1...3 {
            do {
                // Contrast: measured wrongly over pictures and see-through layers.
                try app.performAccessibilityAudit(for: .all.subtracting(.contrast)) { issue in
                    if self.isExpected(issue) { return true }
                    print("AUDIT \(screen): \(issue.compactDescription) | \(issue.element?.debugDescription.prefix(300) ?? "no element")")
                    return false
                }
                return
            } catch let error as NSError where error.code == -56 && attempt < 3 {
                // "Audit failed to complete in time", on a slow CI machine.
                // What an audit finds is never this error.
                print("AUDIT \(screen): not done in time, again")
            }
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
        // Looking once can take 9 s on a slow CI machine.
        wait(for: [shown], timeout: 30)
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

    /// Two-step sign-in: the code screen, a wrong code, and a code that came
    /// too late.
    func testCodeScreen() throws {
        app = XCUIApplication()
        app.launchArguments = ["-uiTestTwoStepSignIn"]
        app.launch()
        type("http://sappho.signin", into: app.textFields["Server URL"])
        type("reader", into: app.textFields["Username"])
        type("secret\n", into: app.secureTextFields["Password"])
        tap(app.buttons["Login"])

        let code = app.textFields["Code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10), "not asked for a code")
        picture("code")
        type("123 456\n", into: code)
        XCTAssertTrue(message(startingWith: "Error: That code didn't work").waitForExistence(timeout: 10))
        picture("code-wrong")
        try audit("code")

        type("a1b2c3d4\n", into: code)
        XCTAssertTrue(message(startingWith: "Error: That took too long").waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["Username"].value as? String, "reader")
        XCTAssertTrue(app.buttons["Login"].isEnabled, "the password is still there")
        picture("code-late")
    }

    private func type(_ text: String, into field: XCUIElement) {
        // A tap while the keyboard is moving can get lost.
        for _ in 1...3 {
            tap(field)
            let focus = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
            if XCTWaiter().wait(for: [focus], timeout: 3) == .completed { break }
        }
        field.typeText(text)
    }

    private func message(startingWith text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    private func picture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: - VoiceOver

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

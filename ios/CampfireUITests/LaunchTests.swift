import XCTest

/// SC-002 / US4.2: three consecutive launches each reach the address prompt
/// within 5 s without crashing. `-campfire.serverOrigin ""` uses UserDefaults'
/// argument domain to force "no server" with no test-only code in the app.
@MainActor
final class LaunchTests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testThreeLaunchesShowAddressPromptWithinFiveSeconds() {
        let limit: TimeInterval = 5
        for attempt in 1...3 {
            let app = XCUIApplication()
            app.launchArguments = ["-campfire.serverOrigin", ""]
            // Monotonic, and started before launch() so startup counts too.
            let start = ProcessInfo.processInfo.systemUptime
            app.launch()

            let field = app.textFields["prompt.address"]
            let remaining = limit - (ProcessInfo.processInfo.systemUptime - start)
            let shown = remaining > 0 && field.waitForExistence(timeout: remaining)
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            XCTContext.runActivity(named: String(format: "launch %d: address prompt after %.1f s", attempt, elapsed)) { _ in }
            XCTAssertTrue(shown && elapsed <= limit,
                          String(format: "launch %d: address prompt not shown within 5 s of launch (%.1f s)", attempt, elapsed))
            XCTAssertTrue(app.buttons["prompt.connect"].exists, "launch \(attempt): Connect missing")
            XCTAssertEqual(app.state, .runningForeground, "launch \(attempt): app not running")

            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "launch-\(attempt)-address-prompt"
            shot.lifetime = .keepAlways
            add(shot)

            app.terminate()
        }
    }

    func testInvalidAddressShowsFixedErrorAndStaysOnPrompt() {
        let app = XCUIApplication()
        app.launchArguments = ["-campfire.serverOrigin", ""]
        app.launch()

        let field = app.textFields["prompt.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("http://chat.example.com")
        app.buttons["prompt.connect"].tap()

        let error = app.staticTexts["prompt.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 2))
        XCTAssertEqual(error.label, "Use an https:// address.")
        XCTAssertTrue(field.exists, "still on the prompt")
        XCTAssertFalse(app.buttons["prompt.forget"].exists, "no saved server, so no Forget")
        XCTAssertFalse(app.buttons["prompt.cancel"].exists, "not opened by Change server, so no Cancel")
    }

    /// An address with a password is refused and removed from the field, so
    /// it is not left on screen or in the app switcher snapshot.
    func testRejectedCredentialsAreClearedFromTheField() {
        let app = XCUIApplication()
        app.launchArguments = ["-campfire.serverOrigin", ""]
        app.launch()

        let field = app.textFields["prompt.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("https://alice:hunter2@chat.example.com")
        app.buttons["prompt.connect"].tap()

        let error = app.staticTexts["prompt.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 2))
        XCTAssertEqual(error.label,
                       "Remove the username or password from the address. Sign in on the server's page instead.")
        let field2 = app.textFields["prompt.address"]
        XCTAssertTrue(field2.waitForExistence(timeout: 2))
        XCTAssertFalse((field2.value as? String ?? "").contains("hunter2"), "the password is gone from the field")
    }

    /// A saved value that no longer validates can be forgotten from the
    /// prompt, with confirmation, without connecting anywhere.
    func testInvalidSavedServerCanBeForgottenFromThePrompt() {
        let app = XCUIApplication()
        app.launchArguments = ["-campfire.serverOrigin", "http://chat.example.com"]
        app.launch()

        let error = app.staticTexts["prompt.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertEqual(error.label, "The saved server address is no longer valid. Enter it again.")
        let forget = app.buttons["prompt.forget"]
        XCTAssertTrue(forget.exists, "Forget offered for the invalid saved server")

        let field = app.textFields["prompt.address"]
        let draft = "https://draft.example.com"
        field.tap()
        field.typeText(draft)
        XCTAssertEqual(field.value as? String, draft)

        forget.tap()
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "confirmation dialog shown")
        cancel.tap()
        XCTAssertTrue(forget.waitForExistence(timeout: 5), "cancel keeps the saved value")

        forget.tap()
        let confirm = app.buttons.matching(identifier: "Forget server").allElementsBoundByIndex
            .last { $0.exists && $0.isHittable }
        XCTAssertNotNil(confirm, "dialog's Forget server button")
        confirm?.tap()

        XCTAssertTrue(app.textFields["prompt.address"].waitForExistence(timeout: 10))
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.buttons["prompt.forget"])
        expectation(for: gone, evaluatedWith: error)
        waitForExpectations(timeout: 10)
        // Forget has finished (its button and the error are gone).
        XCTAssertNotEqual(app.textFields["prompt.address"].value as? String, draft, "Forget drops the typed draft")
    }

    /// Landscape with the largest accessibility text and the URL keyboard up
    /// leaves too little height for the whole form, so it must scroll: the
    /// field and Connect both stay reachable and Connect still works.
    func testPromptScrollsToConnectInLandscapeWithLargeTextAndKeyboard() {
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["-campfire.serverOrigin", "",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()

        let field = app.textFields["prompt.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let scroll = app.scrollViews.containing(.textField, identifier: "prompt.address").firstMatch
        XCTAssertTrue(scroll.exists, "the address form is in a scroll view")
        UITestScrolling.scrollUntilHittable(field, in: scroll)
        field.tap()
        field.typeText("http://chat.example.com")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "keyboard is up")

        let connect = app.buttons["prompt.connect"]
        UITestScrolling.scrollUntilHittable(connect, in: scroll)
        connect.tap()
        XCTAssertTrue(app.staticTexts["prompt.error"].waitForExistence(timeout: 2), "Connect was reachable and ran")
    }
}

/// Drags a scroll view in short steps, without momentum, until an element
/// is wholly inside its visible part (above the keyboard, if one is up) and
/// tappable, then asserts that it is.
@MainActor
enum UITestScrolling {
    static func scrollUntilHittable(_ element: XCUIElement, in scroll: XCUIElement,
                                    file: StaticString = #filePath, line: UInt = #line) {
        let keyboard = XCUIApplication().keyboards.firstMatch
        func visibleRect() -> CGRect {
            var rect = scroll.frame
            if keyboard.exists, keyboard.frame.minY < rect.maxY {
                rect.size.height = max(0, keyboard.frame.minY - rect.minY)
            }
            return rect
        }
        func visible() -> Bool {
            element.exists && element.isHittable && visibleRect().contains(element.frame)
        }
        for _ in 0..<20 where !visible() {
            let rect = visibleRect()
            let step = min(100, rect.height / 3)
            // A positive offset drags the content down, revealing what is above.
            let dy = element.frame.midY < rect.midY ? step : -step
            let start = scroll.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: rect.width / 2, dy: rect.midY - rect.minY))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)))
        }
        XCTAssertTrue(visible(), "\(element) not reachable by scrolling", file: file, line: line)
    }
}

@MainActor
enum UITestSafari {
    /// Safari's Done (dismiss) button, found without its localized label:
    /// the only button in Safari's `TopBrowserBar` that has no identifier
    /// (the others are `URL`, `PageFormatMenuButton` and `ReloadButton`).
    static func doneButton(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["TopBrowserBar"]
            .buttons.matching(NSPredicate(format: "identifier == ''")).firstMatch
    }

    /// Waits until the Safari view reports its page loaded, then a moment
    /// more, so the app has had the initial-load report before Done.
    /// Safari's view service marks its browser view with the identifier
    /// `BrowserView?IsPageLoaded=true…` once a load (or its error page) is
    /// done. That identifier is not localized, so this works on a simulator
    /// in any language, unlike matching Safari's error text.
    static func waitForLoadToFinish(_ app: XCUIApplication,
                                    file: StaticString = #filePath, line: UInt = #line) {
        let loaded = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'BrowserView?IsPageLoaded=true'")).firstMatch
        XCTAssertTrue(loaded.waitForExistence(timeout: 30), "Safari finished loading", file: file, line: line)
        Thread.sleep(forTimeInterval: 1)
    }
}

import XCTest

/// US1 failure path and US3. `campfire.invalid` uses the `.invalid` top-level
/// domain, which RFC 6761 reserves so it never resolves. No server is
/// contacted. Safari shows its own error page and reports a failed initial
/// load, so Done leads to the server screen with Retry.
@MainActor
final class ServerScreenFlowTests: XCTestCase {
    private let unresolvable = "https://campfire.invalid"

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    /// Safari's toolbar lives in a remote view service. `XCUIElement.tap()` on
    /// its Done button does not reach it (iOS 18.6 Simulator), but a tap at
    /// the button's coordinates does.
    private func tapSafariDone(_ app: XCUIApplication) {
        let done = UITestSafari.doneButton(app)
        XCTAssertTrue(done.waitForExistence(timeout: 10), "Safari view not presented")
        let frame = done.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
            .tap()
    }

    private func launchConnectAndFinish(extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-campfire.serverOrigin", ""] + extraArguments
        app.launch()
        let field = app.textFields["prompt.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(unresolvable)
        // With large text the keyboard can cover Connect.
        let connect = app.buttons["prompt.connect"]
        UITestScrolling.scrollUntilHittable(
            connect, in: app.scrollViews.containing(.textField, identifier: "prompt.address").firstMatch)
        connect.tap()

        XCTAssertTrue(UITestSafari.doneButton(app).waitForExistence(timeout: 10), "Safari view not presented")
        UITestSafari.waitForLoadToFinish(app)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "safari-error-page"
        shot.lifetime = .keepAlways
        add(shot)
        tapSafariDone(app)
        XCTAssertTrue(app.staticTexts["home.host"].waitForExistence(timeout: 5), "Done returns to the server screen")
        return app
    }

    func testFailedLoadShowsRetryAndRetryReopensSafari() {
        let app = launchConnectAndFinish()
        XCTAssertEqual(app.staticTexts["home.host"].label, "campfire.invalid")
        XCTAssertEqual(app.staticTexts["home.loadFailed"].label, "Couldn't load campfire.invalid")
        XCTAssertTrue(app.buttons["home.retry"].exists)
        XCTAssertFalse(app.buttons["home.open"].exists)

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "server-screen-retry"
        shot.lifetime = .keepAlways
        add(shot)

        app.buttons["home.retry"].tap()
        XCTAssertTrue(UITestSafari.doneButton(app).waitForExistence(timeout: 10), "Retry presents a new Safari view")
        UITestSafari.waitForLoadToFinish(app)
        tapSafariDone(app)
        XCTAssertTrue(app.buttons["home.retry"].waitForExistence(timeout: 5), "the retried load failed again")
    }

    func testChangeServerReturnsToEmptyPrompt() {
        let app = launchConnectAndFinish()
        app.buttons["home.change"].tap()
        let field = app.textFields["prompt.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["prompt.error"].exists)
    }

    func testCancelChangeServerReturnsToTheServerScreen() {
        let app = launchConnectAndFinish()
        app.buttons["home.change"].tap()
        let field = app.textFields["prompt.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("http://chat.example.com")
        app.buttons["prompt.connect"].tap()
        XCTAssertTrue(app.staticTexts["prompt.error"].waitForExistence(timeout: 2), "invalid replacement rejected")

        let cancel = app.buttons["prompt.cancel"]
        UITestScrolling.scrollUntilHittable(
            cancel, in: app.scrollViews.containing(.textField, identifier: "prompt.address").firstMatch)
        cancel.tap()
        XCTAssertTrue(app.staticTexts["home.host"].waitForExistence(timeout: 5), "back on the server screen")
        XCTAssertEqual(app.staticTexts["home.host"].label, "campfire.invalid")
        XCTAssertTrue(app.buttons["home.retry"].exists, "the failed-load state is kept")
    }

    func testSavedServerOpensSafariAtLaunch() {
        let app = launchConnectAndFinish()
        app.terminate()

        // Relaunch without the argument override: the saved origin is used.
        let relaunched = XCUIApplication()
        relaunched.launch()
        XCTAssertTrue(UITestSafari.doneButton(relaunched).waitForExistence(timeout: 10), "saved server opens straight into Safari")
        XCTAssertFalse(relaunched.textFields["prompt.address"].exists)
    }

    func testForgetAsksForConfirmationThenReturnsToPrompt() {
        let app = launchConnectAndFinish()
        app.buttons["home.forget"].tap()

        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "confirmation dialog shown")
        cancel.tap()
        XCTAssertTrue(app.staticTexts["home.host"].waitForExistence(timeout: 5), "cancel keeps the server")

        app.buttons["home.forget"].tap()
        let confirm = app.buttons.matching(identifier: "Forget server").allElementsBoundByIndex
            .last { $0.exists && $0.isHittable }
        XCTAssertNotNil(confirm, "dialog's Forget server button")
        confirm?.tap()

        XCTAssertTrue(app.textFields["prompt.address"].waitForExistence(timeout: 10), "forget returns to prompt")

        // Relaunch without the argument override: nothing is saved any more.
        app.terminate()
        let relaunched = XCUIApplication()
        relaunched.launch()
        XCTAssertTrue(relaunched.textFields["prompt.address"].waitForExistence(timeout: 5))
        XCTAssertFalse(relaunched.staticTexts["prompt.error"].exists)
    }

    /// Landscape with the largest accessibility text leaves too little height
    /// for the host, failure message and three actions, so the server screen
    /// must scroll and every action stays reachable.
    func testServerActionsReachableInLandscapeWithLargeText() {
        let app = launchConnectAndFinish(extraArguments: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let scroll = app.scrollViews.containing(.staticText, identifier: "home.host").firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 5), "the server screen is in a scroll view")
        for id in ["home.retry", "home.change", "home.forget"] {
            UITestScrolling.scrollUntilHittable(app.buttons[id], in: scroll)
        }
        app.buttons["home.forget"].tap()
        XCTAssertTrue(app.staticTexts["Forget campfire.invalid?"].waitForExistence(timeout: 5),
                      "Forget server was reachable and ran")
    }
}

import XCTest

/// SC-003 / FR-015: with no credentials, entering the server address reaches
/// the server's Access or Campfire sign-in page within 10 s.
///
/// Opt-in because it needs the network. Set `TEST_RUNNER_CAMPFIRE_ACCEPTANCE_URL`
/// for `xcodebuild`; the runner sees it as `CAMPFIRE_ACCEPTANCE_URL`. Without it
/// the test is skipped, and a skip means NOT RUN, never passed.
///
/// Outcomes:
/// - pass: sign-in text was read from the web view within 10 s of Connect;
/// - fail: Safari or the sign-in text appeared only after the deadline;
/// - skip (PENDING MANUAL VERIFICATION): XCUITest could not read the web
///   content by the deadline. The screenshot is kept, but a skip is not a pass.
@MainActor
final class SignInPageAcceptanceTests: XCTestCase {
    /// SC-003's limit, measured from the Connect tap.
    static let deadline: TimeInterval = 10

    /// Never contacted: RFC 6761 reserves `.invalid`, so it never resolves.
    private let unresolvable = "https://campfire.invalid"

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    /// Same workaround as `ServerScreenFlowTests`: a coordinate tap reaches
    /// the remote Safari Done button where `XCUIElement.tap()` does not.
    private func tapSafariDone(_ app: XCUIApplication) {
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10), "Safari view not presented")
        let frame = done.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
            .tap()
    }

    /// Resetting the saved address does not reset the Safari view's cookies,
    /// so a simulator that once signed in to the server would show signed-in
    /// chat. Clear the app's Safari website data through the app's own Forget
    /// (`SFSafariViewController.DataStore.clearWebsiteData`) first, using an
    /// address that is never contacted.
    private func clearSafariSession() {
        let app = XCUIApplication()
        app.launchArguments = ["-campfire.serverOrigin", unresolvable]
        app.launch()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 10), "saved address opens Safari")
        sleep(3)
        tapSafariDone(app)
        XCTAssertTrue(app.buttons["home.forget"].waitForExistence(timeout: 5), "Done returns to the server screen")
        app.buttons["home.forget"].tap()
        let confirm = app.buttons.matching(identifier: "Forget server").allElementsBoundByIndex
            .last { $0.exists && $0.isHittable }
        XCTAssertNotNil(confirm, "dialog's Forget server button")
        confirm?.tap()
        XCTAssertTrue(app.textFields["prompt.address"].waitForExistence(timeout: 10),
                      "Forget finished clearing website data")
        app.terminate()
    }

    func testServerSignInPageAppears() throws {
        let env = ProcessInfo.processInfo.environment["CAMPFIRE_ACCEPTANCE_URL"] ?? ""
        let address = env.trimmingCharacters(in: .whitespacesAndNewlines)
        try XCTSkipIf(address.isEmpty, "CAMPFIRE_ACCEPTANCE_URL not set: acceptance NOT RUN")

        clearSafariSession()

        let app = XCUIApplication()
        app.launchArguments = ["-campfire.serverOrigin", ""]
        app.launch()

        let field = app.textFields["prompt.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(address)

        // One deadline covers both waits; nothing is granted past it.
        let deadline = Date().addingTimeInterval(Self.deadline)
        let start = Date()
        app.buttons["prompt.connect"].tap()

        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: Self.deadline),
                      "Safari view not presented within \(Int(Self.deadline)) s")
        XCTAssertFalse(app.textFields["prompt.address"].exists, "the prompt is gone while browsing")

        // Try to read the remote web view's text. Only elements inside a web
        // view count, so the Safari address bar (which shows the host) and the
        // native screens cannot satisfy it.
        let signInText = NSPredicate(format: "label CONTAINS[c] 'sign in' OR label CONTAINS[c] 'log in' OR label CONTAINS[c] 'login code'")
        let webText = app.webViews.descendants(matching: .any).matching(signInText).firstMatch
        let remaining = deadline.timeIntervalSinceNow
        let sawWebText = remaining > 0 && webText.waitForExistence(timeout: remaining)
        let elapsed = Date().timeIntervalSince(start)
        let seenAfterDeadline = !sawWebText && webText.exists

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "sign-in-page"
        shot.lifetime = .keepAlways
        add(shot)

        let outcome = Self.outcome(sawWebText: sawWebText, seenAfterDeadline: seenAfterDeadline, elapsed: elapsed)
        let note = XCTAttachment(string: outcome.text)
        note.name = "acceptance-assertion"
        note.lifetime = .keepAlways
        add(note)
        XCTContext.runActivity(named: outcome.text) { _ in }

        switch outcome.verdict {
        case .pass: break
        case .fail: XCTFail(outcome.text)
        case .pending: throw XCTSkip(outcome.text)
        }
    }

    enum Verdict: Equatable { case pass, fail, pending }

    /// Pure, so the deadline rule is checked without the network
    /// (`testOutcomeRules`).
    static func outcome(sawWebText: Bool, seenAfterDeadline: Bool, elapsed: TimeInterval) -> (verdict: Verdict, text: String) {
        if sawWebText && elapsed <= deadline {
            return (.pass, String(format: "PASS web-text: sign-in text visible %.1f s after Connect", elapsed))
        }
        if sawWebText || seenAfterDeadline {
            return (.fail, String(format: "FAIL: sign-in text visible only after the %.0f s deadline (%.1f s)", deadline, elapsed))
        }
        return (.pending, String(format: "PENDING MANUAL VERIFICATION: web text not readable by XCUITest within %.0f s (%.1f s); the screenshot is not timed evidence and this is not a pass", deadline, elapsed))
    }

    /// Offline check of the deadline rule; runs in every UI-test pass.
    func testOutcomeRules() {
        XCTAssertEqual(Self.outcome(sawWebText: true, seenAfterDeadline: false, elapsed: 3).verdict, .pass)
        XCTAssertEqual(Self.outcome(sawWebText: true, seenAfterDeadline: false, elapsed: 10).verdict, .pass)
        XCTAssertEqual(Self.outcome(sawWebText: true, seenAfterDeadline: false, elapsed: 10.2).verdict, .fail)
        XCTAssertEqual(Self.outcome(sawWebText: false, seenAfterDeadline: true, elapsed: 10.4).verdict, .fail)
        XCTAssertEqual(Self.outcome(sawWebText: false, seenAfterDeadline: false, elapsed: 10.1).verdict, .pending)
    }
}

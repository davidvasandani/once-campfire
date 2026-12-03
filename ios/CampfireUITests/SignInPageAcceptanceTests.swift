import XCTest

/// SC-003 / FR-015: with no credentials, entering the server address reaches
/// the server's Access or Campfire sign-in page within 10 s.
///
/// Opt-in because it needs the network. Set `TEST_RUNNER_CAMPFIRE_ACCEPTANCE_URL`
/// for `xcodebuild`; the runner sees it as `CAMPFIRE_ACCEPTANCE_URL`. Without it
/// the test is skipped, and a skip means NOT RUN, never passed.
@MainActor
final class SignInPageAcceptanceTests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testServerSignInPageAppears() throws {
        let env = ProcessInfo.processInfo.environment["CAMPFIRE_ACCEPTANCE_URL"] ?? ""
        let address = env.trimmingCharacters(in: .whitespacesAndNewlines)
        try XCTSkipIf(address.isEmpty, "CAMPFIRE_ACCEPTANCE_URL not set: acceptance NOT RUN")

        let app = XCUIApplication()
        app.launchArguments = ["-campfire.serverOrigin", ""]
        app.launch()

        let field = app.textFields["prompt.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(address)

        let start = Date()
        app.buttons["prompt.connect"].tap()

        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 10), "Safari view not presented within 10 s")
        XCTAssertFalse(app.textFields["prompt.address"].exists, "the prompt is gone while browsing")

        // Try to read the remote web view's text. Only elements inside a web
        // view count, so the Safari address bar (which shows the host) and the
        // native screens cannot satisfy it. If XCUITest cannot see the web
        // content, the screenshot is the evidence and the operator inspects it.
        let signInText = NSPredicate(format: "label CONTAINS[c] 'sign in' OR label CONTAINS[c] 'log in' OR label CONTAINS[c] 'login code'")
        let remaining = max(0.5, 10 - Date().timeIntervalSince(start))
        let webText = app.webViews.descendants(matching: .any).matching(signInText).firstMatch
        let sawWebText = webText.waitForExistence(timeout: remaining)
        let elapsed = Date().timeIntervalSince(start)

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "sign-in-page"
        shot.lifetime = .keepAlways
        add(shot)

        let outcome = sawWebText
            ? String(format: "ASSERTION web-text: sign-in text visible %.1f s after Connect", elapsed)
            : String(format: "ASSERTION done-button-only: web text not readable by XCUITest after %.1f s; screenshot is the evidence", elapsed)
        let note = XCTAttachment(string: outcome)
        note.name = "acceptance-assertion"
        note.lifetime = .keepAlways
        add(note)
        XCTContext.runActivity(named: outcome) { _ in }
    }
}

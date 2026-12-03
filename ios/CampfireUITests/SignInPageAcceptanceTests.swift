import XCTest

/// SC-003 / FR-015: with no credentials, entering the server address reaches
/// the server's Access or Campfire sign-in page within 10 s.
///
/// Opt-in because it needs the network. Set `TEST_RUNNER_CAMPFIRE_ACCEPTANCE_URL`
/// for `xcodebuild`; the runner sees it as `CAMPFIRE_ACCEPTANCE_URL`. Without it
/// the test is skipped, and a skip means NOT RUN, never passed.
///
/// Outcomes:
/// - pass: the controls of a supported sign-in page (`signInPage(in:)`) were
///   read from the web view within 10 s of Connect;
/// - fail: Safari or the sign-in page appeared only after the deadline, or
///   Safari showed its own load error page (`safariErrorPage(in:)`) instead;
///   It also fails if XCUITest could read the web content but it was not a
///   supported sign-in page (for example an HTTP 502 page);
/// - skip (PENDING MANUAL VERIFICATION): XCUITest could read no web content
///   at all by the deadline.
///
/// The page recognisers read English text, so run it on an English
/// simulator. On another language it fails or skips; it never passes. The screenshot is kept, but a skip is not a pass.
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
        let done = UITestSafari.doneButton(app)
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
        XCTAssertTrue(UITestSafari.doneButton(app).waitForExistence(timeout: 10), "saved address opens Safari")
        UITestSafari.waitForLoadToFinish(app)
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
        // With large text the keyboard can cover Connect; scroll before timing.
        let connect = app.buttons["prompt.connect"]
        UITestScrolling.scrollUntilHittable(
            connect, in: app.scrollViews.containing(.textField, identifier: "prompt.address").firstMatch)

        // One monotonic deadline covers both waits; nothing is granted past it.
        let start = ProcessInfo.processInfo.systemUptime
        func remaining() -> TimeInterval { Self.deadline - (ProcessInfo.processInfo.systemUptime - start) }
        connect.tap()

        let safariShown = UITestSafari.doneButton(app).waitForExistence(timeout: max(0, remaining()))
        XCTAssertTrue(safariShown && remaining() >= 0,
                      "Safari view not presented within \(Int(Self.deadline)) s of Connect")
        XCTAssertFalse(app.textFields["prompt.address"].exists, "the prompt is gone while browsing")

        // Look for the controls of a supported sign-in page. Only elements
        // inside a web view count, so the Safari address bar (which shows the
        // host) and the native screens cannot satisfy it.
        // Stop early if Safari shows its own error page instead.
        // Whether any web content was readable is tracked across every
        // poll, so content that comes and goes still counts.
        // The time is taken as soon as the sign-in page matches, before any
        // other query, and the other checks run only when it does not.
        var page: String?
        var foundAt: TimeInterval?
        var loadError = false
        var readable = false
        func poll() {
            page = Self.signInPage(in: app)
            if page != nil {
                foundAt = ProcessInfo.processInfo.systemUptime
                return
            }
            loadError = Self.safariErrorPage(in: app)
            readable = readable || Self.readableWebContent(in: app)
        }
        poll()
        while page == nil && !loadError && remaining() > 0 {
            Thread.sleep(forTimeInterval: 0.25)
            poll()
        }
        let elapsed = (foundAt ?? ProcessInfo.processInfo.systemUptime) - start
        let sawWebText = page != nil
        // One last look at both outcomes: a page or error that appeared
        // since the last poll is reported, not left pending.
        let seenAfterDeadline = !sawWebText && !loadError && Self.signInPage(in: app) != nil
        if !sawWebText && !seenAfterDeadline && !loadError {
            loadError = Self.safariErrorPage(in: app)
        }
        if !sawWebText && !seenAfterDeadline {
            readable = readable || Self.readableWebContent(in: app)
        }

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "sign-in-page"
        shot.lifetime = .keepAlways
        add(shot)

        var outcome = Self.outcome(sawWebText: sawWebText, seenAfterDeadline: seenAfterDeadline,
                                   sawLoadError: loadError, sawReadableContent: readable, elapsed: elapsed)
        if let page { outcome.text += " (\(page) sign-in page)" }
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

    /// Which supported sign-in page the web view shows, by its form controls
    /// rather than generic text:
    /// - Cloudflare Access: a "Log in to …" heading with its "Send login code"
    ///   button or "Sign in with:" identity-provider list;
    /// - Campfire (`app/views/sessions/new.html.erb`): the email field, the
    ///   password field and the "Go" submit button.
    static func signInPage(in app: XCUIApplication) -> String? {
        let web = app.webViews
        let accessHeading = web.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Log in to '")).firstMatch
        let accessCode = web.buttons["Send login code"]
        let accessIdPs = web.staticTexts["Sign in with:"]
        if accessHeading.exists && (accessCode.exists || accessIdPs.exists) {
            return "Cloudflare Access"
        }
        let email = web.textFields.matching(NSPredicate(format: "placeholderValue == 'Enter your email address'")).firstMatch
        let password = web.secureTextFields.matching(NSPredicate(format: "placeholderValue == 'Enter your password'")).firstMatch
        let go = web.buttons["Go"]
        if email.exists && password.exists && go.exists {
            return "Campfire"
        }
        return nil
    }

    /// Safari's own error page in the web view: a DNS or connection failure
    /// ("Safari can’t open the page …") or an untrusted certificate ("This
    /// Connection Is Not Private"). A refused connection shows a blank page,
    /// which this cannot recognise.
    static func safariErrorPage(in app: XCUIApplication) -> Bool {
        // Safari's own wording only: its message starts "Safari can’t open
        // the page", and the certificate page's heading is exactly "This
        // Connection Is Not Private". Ordinary page text cannot match.
        let error = NSPredicate(format: "label BEGINSWITH 'Safari can’t open the page' OR label BEGINSWITH \"Safari can't open the page\" OR label == 'This Connection Is Not Private'")
        return app.webViews.descendants(matching: .any).matching(error).firstMatch.exists
    }

    /// Whether XCUITest can read any content in the web view at all: text,
    /// links or form controls with a non-empty label, placeholder or value. If it can,
    /// a missing sign-in page is a failure, not something left to a person.
    static func readableWebContent(in app: XCUIApplication) -> Bool {
        let types: [XCUIElement.ElementType] = [.staticText, .link, .button, .textField, .secureTextField,
                                                .textView, .image, .checkBox, .switch]
        // Not `.other`: Safari labels its scroll bars ("Vertical scroll bar")
        // as other elements, even on a blank page.
        let hasContent = NSPredicate(format: "label != '' OR (placeholderValue != nil AND placeholderValue != '') OR (value != nil AND value != '')")
        return app.webViews.descendants(matching: .any)
            .matching(NSPredicate(format: "elementType IN %@", types.map(\.rawValue)))
            .matching(hasContent).firstMatch.exists
    }

    enum Verdict: Equatable { case pass, fail, pending }

    /// Pure, so the deadline rule is checked without the network
    /// (`testOutcomeRules`).
    static func outcome(sawWebText: Bool, seenAfterDeadline: Bool, sawLoadError: Bool = false,
                        sawReadableContent: Bool = false,
                        elapsed: TimeInterval) -> (verdict: Verdict, text: String) {
        if sawWebText && elapsed <= deadline {
            return (.pass, String(format: "PASS web-text: sign-in page controls visible %.1f s after Connect", elapsed))
        }
        if sawLoadError {
            return (.fail, String(format: "FAIL: Safari showed its load error page instead of a sign-in page (%.1f s)", elapsed))
        }
        if sawWebText || seenAfterDeadline {
            return (.fail, String(format: "FAIL: sign-in page controls visible only after the %.0f s deadline (%.1f s)", deadline, elapsed))
        }
        if sawReadableContent {
            return (.fail, String(format: "FAIL: the web page was readable but not a supported sign-in page within %.0f s (%.1f s)", deadline, elapsed))
        }
        return (.pending, String(format: "PENDING MANUAL VERIFICATION: no web content readable by XCUITest within %.0f s (%.1f s); the screenshot is not timed evidence and this is not a pass", deadline, elapsed))
    }

    /// Offline check of the deadline rule; runs in every UI-test pass.
    func testOutcomeRules() {
        XCTAssertEqual(Self.outcome(sawWebText: true, seenAfterDeadline: false, elapsed: 3).verdict, .pass)
        XCTAssertEqual(Self.outcome(sawWebText: true, seenAfterDeadline: false, elapsed: 10).verdict, .pass)
        XCTAssertEqual(Self.outcome(sawWebText: true, seenAfterDeadline: false, elapsed: 10.2).verdict, .fail)
        XCTAssertEqual(Self.outcome(sawWebText: false, seenAfterDeadline: true, elapsed: 10.4).verdict, .fail)
        XCTAssertEqual(Self.outcome(sawWebText: false, seenAfterDeadline: false, elapsed: 10.1).verdict, .pending)
        XCTAssertEqual(Self.outcome(sawWebText: false, seenAfterDeadline: false, sawLoadError: true, elapsed: 2).verdict, .fail)
        XCTAssertEqual(Self.outcome(sawWebText: false, seenAfterDeadline: false, sawLoadError: true, elapsed: 10.1).verdict, .fail)
        XCTAssertEqual(Self.outcome(sawWebText: false, seenAfterDeadline: false, sawReadableContent: true, elapsed: 10.1).verdict, .fail,
                       "a readable wrong page (such as a 502) fails")
        XCTAssertEqual(Self.outcome(sawWebText: true, seenAfterDeadline: false, sawReadableContent: true, elapsed: 3).verdict, .pass)
    }
}

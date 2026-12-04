import XCTest

/// The whole flow against a real Campfire server. Opt-in: without
/// `TEST_RUNNER_CAMPFIRE_E2E_URL` it is skipped, and a skip means it did not
/// run. Use a disposable simulator and a disposable server.
///
/// Environment (each prefixed `TEST_RUNNER_` on the xcodebuild command line):
/// - `CAMPFIRE_E2E_URL`: the server's HTTPS origin.
/// - `CAMPFIRE_E2E_EMAIL`, `CAMPFIRE_E2E_PASSWORD`: a member's sign-in.
/// - `CAMPFIRE_E2E_ROOM`: the name of a room that member is in.
/// - `CAMPFIRE_E2E_BOT_URL`: a bot's messages URL for that room
///   (`…/rooms/<id>/<bot key>/messages`), standing in for a second client.
/// - `CAMPFIRE_E2E_CATCH_UP=1` (optional): after the exchange the test sends
///   `restart the server now <stamp>` and waits for three messages,
///   `catch-up <stamp> 1` to `catch-up <stamp> 3`, that whoever runs the
///   test adds while the server is stopped. Each must show exactly once.
@MainActor
final class NativeChatEndToEndTests: XCTestCase {
    private var app: XCUIApplication!
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func setting(_ name: String) throws -> String {
        let value = ProcessInfo.processInfo.environment[name] ?? ""
        try XCTSkipIf(value.isEmpty, "\(name) is not set; the end-to-end test did not run")
        return value
    }

    func testSignInChatBothWaysRelaunchAndSignOut() async throws {
        let origin = try setting("CAMPFIRE_E2E_URL")
        let email = try setting("CAMPFIRE_E2E_EMAIL")
        let password = try setting("CAMPFIRE_E2E_PASSWORD")
        let roomName = try setting("CAMPFIRE_E2E_ROOM")
        let botURL = try XCTUnwrap(URL(string: try setting("CAMPFIRE_E2E_BOT_URL")))
        let stamp = String(UUID().uuidString.prefix(8))

        // 1. Choose the server. Sign-in opens in the system browser.
        app = XCUIApplication()
        app.launchArguments = ["-campfire.serverOrigin", ""]
        app.launch()
        let field = app.textFields["prompt.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(origin)
        app.buttons["prompt.connect"].tap()
        // A session left in Keychain by an earlier run is restored at once.
        // Sign it out, so this run goes through the browser.
        if app.buttons["rooms.account"].waitForExistence(timeout: 8) {
            app.buttons["rooms.account"].tap()
            app.buttons["account.signOut"].tap()
            XCTAssertTrue(app.buttons["signedOut.signIn"].waitForExistence(timeout: 10))
            app.buttons["signedOut.signIn"].tap()
        }
        allowBrowserSignIn()

        // 2. Cancel once: the native signed-out screen is usable.
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 20), "browser sheet's Cancel")
        cancel.tap()
        XCTAssertTrue(app.buttons["signedOut.signIn"].waitForExistence(timeout: 10), "cancelling returns to a native screen")
        XCTAssertFalse(app.staticTexts["signedOut.notice"].exists, "cancelling is not an error")
        attach("after-cancel")

        // 3. Sign in on the server's own page, then allow the app.
        app.buttons["signedOut.signIn"].tap()
        allowBrowserSignIn()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 20), "sign-in page")
        let emailField = web.textFields.firstMatch
        if emailField.waitForExistence(timeout: 10) {
            emailField.tap()
            emailField.typeText(email)
            let passwordField = web.secureTextFields.firstMatch
            passwordField.tap()
            passwordField.typeText(password + "\n")
            // Safari offers to save the password, over the page.
            let notNow = app.buttons["Not Now"]
            if notNow.waitForExistence(timeout: 5) { notNow.tap() }
        }
        let allow = web.buttons["Allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 20), "the server asks before giving the app a session")
        attach("consent")
        allow.tap()

        // 4. Straight to the native room list.
        let room = app.staticTexts[roomName]
        XCTAssertTrue(room.waitForExistence(timeout: 20), "native room list after sign-in")
        XCTAssertEqual(app.webViews.count, 0, "no web content after sign-in")
        attach("room-list")

        // 5. Open the room, send, and see it once.
        room.tap()
        let composer = app.textFields["composer.field"]
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        let outgoing = "from the iPhone \(stamp)"
        composer.tap()
        composer.typeText(outgoing)
        app.buttons["composer.send"].tap()
        let sent = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", outgoing))
        XCTAssertTrue(sent.firstMatch.waitForExistence(timeout: 10))

        // 6. The other client has it, and its reply arrives without a refresh.
        let seenByOther = try await botMessages(botURL)
        XCTAssertTrue(seenByOther.contains(outgoing), "the message reached the server's other clients")
        let reply = "reply from the other client \(stamp)"
        try await botPost(botURL, reply)
        let received = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", reply))
        XCTAssertTrue(received.firstMatch.waitForExistence(timeout: 10), "the reply arrived live")
        XCTAssertEqual(shown(outgoing), 1, "the sent message shows once")
        XCTAssertEqual(shown(reply), 1, "the reply shows once")
        attach("conversation")

        // 7. Optional: the server restarts and the app catches up.
        if ProcessInfo.processInfo.environment["CAMPFIRE_E2E_CATCH_UP"] == "1" {
            composer.tap()
            composer.typeText("restart the server now \(stamp)")
            app.buttons["composer.send"].tap()
            for number in 1...3 {
                let missed = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "catch-up \(stamp) \(number)"))
                XCTAssertTrue(missed.firstMatch.waitForExistence(timeout: 120), "catch-up \(number) arrived after reconnecting")
            }
            for number in 1...3 {
                XCTAssertEqual(shown("catch-up \(stamp) \(number)"), 1, "catch-up \(number) shows once")
            }
            attach("after-catch-up")
        }

        // 8. Relaunch: the session is restored without the browser.
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.staticTexts[roomName].waitForExistence(timeout: 20), "rooms after relaunch")
        XCTAssertEqual(app.webViews.count, 0)
        attach("relaunch")

        // 9. Sign out: back to the native signed-out screen, and it sticks.
        app.buttons["rooms.account"].tap()
        XCTAssertTrue(app.buttons["account.signOut"].waitForExistence(timeout: 10))
        attach("account")
        app.buttons["account.signOut"].tap()
        XCTAssertTrue(app.buttons["signedOut.signIn"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["signedOut.signIn"].waitForExistence(timeout: 10), "signed out after relaunch")
        attach("signed-out")
    }

    /// How many messages on screen contain the text. Each message's text
    /// carries its own identifier, so one message is counted once however
    /// the accessibility tree nests it.
    private func shown(_ text: String) -> Int {
        let matches = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'message.body.' AND label CONTAINS %@", text))
        return Set(matches.allElementsBoundByIndex.map(\.identifier)).count
    }

    /// iOS asks before an app opens a sign-in page that can use Safari's
    /// cookies.
    private func allowBrowserSignIn() {
        let button = springboard.alerts.buttons["Continue"]
        guard button.waitForExistence(timeout: 10) else { return }
        // A tap while the alert is still animating in is dropped.
        for _ in 0..<5 where button.exists {
            Thread.sleep(forTimeInterval: 1)
            if button.exists && button.isHittable { button.tap() }
        }
        XCTAssertFalse(button.exists, "the system's sign-in alert was answered")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func botPost(_ url: URL, _ text: String) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(text.utf8)
        request.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 201)
    }

    private func botMessages(_ url: URL) async throws -> String {
        let (data, _) = try await URLSession.shared.data(from: url)
        return String(decoding: data, as: UTF8.self)
    }
}

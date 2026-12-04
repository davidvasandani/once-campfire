import XCTest

/// The native screen a member is on whenever a server is chosen and there is
/// no session: after a failed or cancelled sign-in, a sign-out, or an ended
/// session. `https://campfire.invalid` never resolves (RFC 6761), so Connect
/// ends there without contacting anything or opening the browser.
///
/// Run only on a disposable simulator: Connect saves the address and Forget
/// removes it.
@MainActor
final class SignedOutFlowTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-campfire.serverOrigin", ""]
        app.launch()

        let field = app.textFields["prompt.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("https://campfire.invalid")
        app.buttons["prompt.connect"].tap()
        XCTAssertTrue(app.staticTexts["signedOut.notice"].waitForExistence(timeout: 30))
    }

    func testUnreachableServerLandsOnTheSignedOutScreen() {
        XCTAssertEqual(app.staticTexts["signedOut.host"].label, "campfire.invalid")
        XCTAssertEqual(app.staticTexts["signedOut.notice"].label, "Couldn't reach the server. Check your connection and try again.")
        XCTAssertTrue(app.buttons["signedOut.signIn"].isEnabled)
        XCTAssertTrue(app.buttons["signedOut.change"].isEnabled)
        XCTAssertTrue(app.buttons["signedOut.forget"].isEnabled)

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "signed-out"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testSignInCanBeTriedAgain() {
        app.buttons["signedOut.signIn"].tap()

        // Unreachable again: back on the same screen, still usable.
        let enabled = NSPredicate(format: "exists == true AND enabled == true")
        expectation(for: enabled, evaluatedWith: app.buttons["signedOut.signIn"])
        waitForExpectations(timeout: 30)
        XCTAssertTrue(app.staticTexts["signedOut.notice"].exists)
    }

    func testChangeServerAndCancel() {
        app.buttons["signedOut.change"].tap()
        XCTAssertTrue(app.textFields["prompt.address"].waitForExistence(timeout: 5))

        app.buttons["prompt.cancel"].tap()
        XCTAssertTrue(app.staticTexts["signedOut.host"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["signedOut.host"].label, "campfire.invalid")
    }

    func testForgetServerReturnsToThePrompt() {
        app.buttons["signedOut.forget"].tap()
        let confirm = app.buttons.matching(identifier: "Forget server").allElementsBoundByIndex
            .last { $0.exists && $0.isHittable }
        XCTAssertNotNil(confirm, "dialog's Forget server button")
        confirm?.tap()

        XCTAssertTrue(app.textFields["prompt.address"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["prompt.cancel"].exists)
        XCTAssertFalse(app.buttons["prompt.forget"].exists)
    }
}

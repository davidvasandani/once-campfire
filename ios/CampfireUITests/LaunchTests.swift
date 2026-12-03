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
        for attempt in 1...3 {
            let app = XCUIApplication()
            app.launchArguments = ["-campfire.serverOrigin", ""]
            app.launch()

            let field = app.textFields["prompt.address"]
            XCTAssertTrue(field.waitForExistence(timeout: 5), "launch \(attempt): address prompt not shown within 5 s")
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
    }
}

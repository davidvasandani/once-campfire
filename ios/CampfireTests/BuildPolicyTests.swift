import XCTest
@testable import Campfire

/// Checks the built app's Info.plist, so "no TLS bypass", "no background
/// claims" and "no permission prompts" are facts, not comments
/// (FR-008, FR-009, principle 25). The unit tests are hosted by Campfire.app,
/// so `Bundle.main` is the app under test.
final class BuildPolicyTests: XCTestCase {
    private var info: [String: Any] {
        Bundle.main.infoDictionary ?? [:]
    }

    func testHostBundleIsTheApp() {
        XCTAssertEqual(Bundle.main.bundleIdentifier, "dev.vasandani.campfire")
    }

    func testNoAppTransportSecurityExceptions() {
        XCTAssertNil(info["NSAppTransportSecurity"], "no ATS key may exist, so no TLS bypass option exists")
    }

    func testNoBackgroundModes() {
        XCTAssertNil(info["UIBackgroundModes"], "the app claims no background work or push")
    }

    /// Chat is text only and sign-in is the system browser's, so the app
    /// asks for no device permission at all.
    func testNoPrivacyUsageKeys() {
        let privacyKeys = info.keys.filter { $0.hasPrefix("NS") && $0.hasSuffix("UsageDescription") }
        XCTAssertEqual(privacyKeys, [])
    }

    /// The sign-in callback is captured by the authentication session, so
    /// the app registers no URL scheme another app could contest.
    func testNoRegisteredURLSchemes() {
        XCTAssertNil(info["CFBundleURLTypes"])
    }

    /// App Store Connect refuses a build without an icon in the asset
    /// catalog, named by this key.
    func testAppIconIsDeclaredAndPresent() {
        let icons = info["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]

        XCTAssertEqual(primary?["CFBundleIconName"] as? String, "AppIcon")
        XCTAssertFalse((primary?["CFBundleIconFiles"] as? [String] ?? []).isEmpty, "the asset catalog produced icon files")
    }

    func testVersion() {
        XCTAssertEqual(info["CFBundleShortVersionString"] as? String, "1.1")
    }

    func testMinimumOSVersionIs18() {
        XCTAssertEqual(info["MinimumOSVersion"] as? String, "18.0")
    }

    func testIPhoneOnly() {
        XCTAssertEqual(info["UIDeviceFamily"] as? [Int], [1])
    }
}

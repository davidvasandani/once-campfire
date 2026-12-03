import XCTest
@testable import Campfire

/// Checks the built app's Info.plist, so "no TLS bypass", "no background
/// claims" and "permission prompts carry a purpose" are facts, not comments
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

    func testCameraAndMicrophonePurposeStringsArePresent() {
        for key in ["NSCameraUsageDescription", "NSMicrophoneUsageDescription"] {
            let text = (info[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            XCTAssertFalse(text.isEmpty, "\(key) must be non-empty")
        }
    }

    func testNoUnusedPrivacyKeys() {
        let privacyKeys = info.keys.filter { $0.hasPrefix("NS") && $0.hasSuffix("UsageDescription") }
        XCTAssertEqual(Set(privacyKeys), ["NSCameraUsageDescription", "NSMicrophoneUsageDescription"])
    }

    func testMinimumOSVersionIs18() {
        XCTAssertEqual(info["MinimumOSVersion"] as? String, "18.0")
    }

    func testIPhoneOnly() {
        XCTAssertEqual(info["UIDeviceFamily"] as? [Int], [1])
    }
}

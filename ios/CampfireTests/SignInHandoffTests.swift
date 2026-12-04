import CryptoKit
import XCTest
@testable import Campfire

final class SignInHandoffTests: XCTestCase {
    private let state = "state-0123456789abcdef"
    /// The key and box the server's own tests use
    /// (`authorizations_controller_test.rb`), so the two implementations
    /// are held to each other.
    private let accessKey = Data("private-key-for-the-box-tests-01".utf8)
    private let box = "y9ecGjbl_Sx55UNjzDr8qyHpV6D1YAyPhz63Gbd4lC7jSwT26p4EOHrmLxtjsV6wvLRV2411nIAagBDjjs1UdTFRLdXLUp-Ck8fGm-NHpNylkvCNDbM7ETRGL0aBuA"
    private let code = "c29tZS1yYW5kb20tY29kZS12YWx1ZS0wMTIzNDU2Nzg5"

    func testVerifierAndChallengeFollowRFC7636() {
        // RFC 7636 appendix B.
        XCTAssertEqual(
            PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        )
        let verifier = PKCE.makeVerifier()
        XCTAssertEqual(verifier.count, 43)
        XCTAssertNotEqual(verifier, PKCE.makeVerifier())
        XCTAssertEqual(PKCE.makeState().count, 22)
        XCTAssertNil(verifier.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")))
    }

    func testRequestCarriesTheChallengeButNotTheVerifier() throws {
        let request = SignInHandoff.makeRequest(origin: Fixture.origin, deviceName: "Ann's iPhone", verifier: "v" + String(repeating: "x", count: 42), state: state, accessKey: accessKey)
        let components = try XCTUnwrap(URLComponents(url: request.url, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })

        XCTAssertEqual(components.scheme, "https")
        XCTAssertEqual(components.host, "chat.example.com")
        XCTAssertEqual(components.path, "/native/authorization/new")
        XCTAssertEqual(query, [
            "code_challenge": PKCE.challenge(for: request.verifier),
            "state": state,
            "device_name": "Ann's iPhone",
            "access_key": "u1PmOd3J0i_lPtN_Ew1bQrH_43QvOBEspp3VDsY1bxg",
        ])
        XCTAssertFalse(request.url.absoluteString.contains(request.verifier))
        XCTAssertFalse(request.url.absoluteString.contains(PKCE.base64URL(accessKey)))
    }

    func testAcceptsTheCallbackItAskedFor() {
        XCTAssertEqual(
            grant("campfire://native-authorization?code=\(code)&state=\(state)"),
            .success(SignInGrant(code: code, accessToken: nil))
        )
        XCTAssertEqual(
            grant("campfire://native-authorization?code=\(code)&state=\(state)&access_token_box=\(box)"),
            .success(SignInGrant(code: code, accessToken: Fixture.accessToken))
        )
    }

    func testSealedBoxOpensOnlyWithItsKeyAndState() {
        XCTAssertEqual(SealedBox.open(box, with: accessKey, context: state), Fixture.accessToken)
        XCTAssertNil(SealedBox.open(box, with: accessKey, context: "another-state-0123456789"))
        XCTAssertNil(SealedBox.open(box, with: SealedBox.makeKey(), context: state))
        XCTAssertNil(SealedBox.open(String(box.dropLast(2)) + "AA", with: accessKey, context: state))
        XCTAssertNil(SealedBox.open("short", with: accessKey, context: state))
        XCTAssertNil(SealedBox.open("not base64 !!", with: accessKey, context: state))
        XCTAssertEqual(SealedBox.makeKey().count, 32)
        XCTAssertNotEqual(SealedBox.makeKey(), SealedBox.makeKey())
    }

    func testCancelOnTheServerPageIsADenial() {
        XCTAssertEqual(grant("campfire://native-authorization?error=access_denied&state=\(state)"), .failure(.denied))
    }

    func testRefusesAnythingElse() {
        let refused = [
            "campfire://native-authorization?code=\(code)&state=another-state-0123456789",
            "campfire://native-authorization?code=\(code)",
            "campfire://native-authorization?state=\(state)",
            "campfire://native-authorization?code=short&state=\(state)",
            "campfire://native-authorization?code=\(code)%20x&state=\(state)",
            "campfire://native-authorization?code=\(code)&code=\(code)&state=\(state)",
            // An Access token in the clear is never accepted.
            "campfire://native-authorization?code=\(code)&state=\(state)&access_token=\(Fixture.accessToken)",
            "campfire://native-authorization?code=\(code)&state=\(state)&access_token_box=not-a-box",
            "campfire://native-authorization?code=\(code)&state=\(state)&access_token_box=\(String(box.dropLast(3)))AAA",
            "campfire://elsewhere?code=\(code)&state=\(state)",
            "campfire://native-authorization/path?code=\(code)&state=\(state)",
            "campfire://user@native-authorization?code=\(code)&state=\(state)",
            "https://native-authorization?code=\(code)&state=\(state)",
            "other://native-authorization?code=\(code)&state=\(state)",
            // A denial for a request this app didn't make is not a denial.
            "campfire://native-authorization?error=access_denied&state=wrong-state-0123456789",
        ]
        for text in refused {
            XCTAssertEqual(grant(text), .failure(.invalid), text)
        }
    }

    func testAccessTokenShape() {
        XCTAssertTrue(SignInHandoff.isAccessToken(Fixture.accessToken))
        XCTAssertFalse(SignInHandoff.isAccessToken("a..c"))
        XCTAssertFalse(SignInHandoff.isAccessToken("a.b.c.d"))
        XCTAssertFalse(SignInHandoff.isAccessToken("a.b.c\r\nX: y"))
        XCTAssertFalse(SignInHandoff.isAccessToken("a." + String(repeating: "b", count: 5000) + ".c"))
    }

    private func grant(_ text: String) -> Result<SignInGrant, HandoffError> {
        let request = SignInRequest(url: Fixture.origin.url, verifier: "unused", state: state, accessKey: accessKey)
        return SignInHandoff.grant(from: URL(string: text)!, for: request)
    }
}

import CryptoKit
import XCTest
@testable import Campfire

final class SignInHandoffTests: XCTestCase {
    private let state = "state-0123456789abcdef"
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
        let request = SignInHandoff.makeRequest(origin: Fixture.origin, deviceName: "Ann's iPhone", verifier: "v" + String(repeating: "x", count: 42), state: state)
        let components = try XCTUnwrap(URLComponents(url: request.url, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })

        XCTAssertEqual(components.scheme, "https")
        XCTAssertEqual(components.host, "chat.example.com")
        XCTAssertEqual(components.path, "/native/authorization/new")
        XCTAssertEqual(query, [
            "code_challenge": PKCE.challenge(for: request.verifier),
            "state": state,
            "device_name": "Ann's iPhone",
        ])
        XCTAssertFalse(request.url.absoluteString.contains(request.verifier))
    }

    func testAcceptsTheCallbackItAskedFor() {
        XCTAssertEqual(
            grant("campfire://native-authorization?code=\(code)&state=\(state)"),
            .success(SignInGrant(code: code, accessToken: nil))
        )
        XCTAssertEqual(
            grant("campfire://native-authorization?code=\(code)&state=\(state)&access_token=\(Fixture.accessToken)"),
            .success(SignInGrant(code: code, accessToken: Fixture.accessToken))
        )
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
            "campfire://native-authorization?code=\(code)&state=\(state)&access_token=not-a-token",
            "campfire://native-authorization?code=\(code)&state=\(state)&access_token=a.b",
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
        SignInHandoff.grant(from: URL(string: text)!, expectedState: state)
    }
}

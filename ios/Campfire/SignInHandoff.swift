import Foundation

/// The browser half of signing in (`contracts/handoff.md`). The app opens
/// the server's authorization page in the system browser and gets back a
/// single-use code on its own URL scheme, with the person's Cloudflare
/// Access token sealed to a key made for the one sign-in when the server is
/// behind Access.
struct SignInRequest: Equatable, Sendable {
    let url: URL
    let verifier: String
    let state: String
    /// The private half of the key the server seals the Access token to.
    /// It lives for this sign-in only and is never stored.
    let accessKey: Data
}

struct SignInGrant: Equatable, Sendable {
    let code: String
    /// The person's Cloudflare Access token, when the server is behind Access.
    let accessToken: String?
}

enum HandoffError: Error, Equatable, Sendable {
    /// The person chose Cancel on the server's page.
    case denied
    /// The answer isn't one this app asked for, or isn't well formed.
    case invalid
}

enum SignInHandoff {
    static let callbackScheme = "campfire"
    static let callbackHost = "native-authorization"

    static func makeRequest(
        origin: ServerOrigin,
        deviceName: String,
        verifier: String = PKCE.makeVerifier(),
        state: String = PKCE.makeState(),
        accessKey: Data = SealedBox.makeKey()
    ) -> SignInRequest {
        var components = URLComponents(url: origin.url, resolvingAgainstBaseURL: false) ?? URLComponents()
        components.path = "/native/authorization/new"
        components.queryItems = [
            URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: verifier)),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "device_name", value: deviceName),
            URLQueryItem(name: "access_key", value: SealedBox.publicKey(for: accessKey)),
        ]
        // An origin always forms a URL; the fallback is never reached.
        return SignInRequest(url: components.url ?? origin.url, verifier: verifier, state: state, accessKey: accessKey)
    }

    /// Accepts only `campfire://native-authorization` with the state this
    /// app sent. Anything else is refused, whatever it carries.
    static func grant(from callback: URL, for request: SignInRequest) -> Result<SignInGrant, HandoffError> {
        let expectedState = request.state
        guard let components = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              components.scheme == callbackScheme,
              components.host == callbackHost,
              components.user == nil, components.password == nil, components.port == nil,
              components.path.isEmpty || components.path == "/" else { return .failure(.invalid) }

        var values: [String: String] = [:]
        for item in components.queryItems ?? [] {
            // A repeated parameter is ambiguous, so it is refused.
            guard values[item.name] == nil, let value = item.value else { return .failure(.invalid) }
            values[item.name] = value
        }

        guard let state = values["state"], constantTimeEqual(state, expectedState) else { return .failure(.invalid) }
        if values["error"] != nil { return .failure(.denied) }
        guard let code = values["code"], matches(code, codeCharacters, 20...128) else { return .failure(.invalid) }

        // The Access token comes sealed to this request's key, and never
        // in the clear: a bare one is not something this app's server sends.
        guard values["access_token"] == nil else { return .failure(.invalid) }
        var accessToken: String?
        if let box = values["access_token_box"] {
            guard let token = SealedBox.open(box, with: request.accessKey, context: request.state),
                  isAccessToken(token) else { return .failure(.invalid) }
            accessToken = token
        }
        return .success(SignInGrant(code: code, accessToken: accessToken))
    }

    /// Three base64url segments, like any JWT, and no larger than a header
    /// can reasonably carry.
    static func isAccessToken(_ token: String) -> Bool {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        return token.utf8.count <= 4096 && parts.count == 3
            && parts.allSatisfy { !$0.isEmpty && matches(String($0), codeCharacters, 1...4096) }
    }

    private static let codeCharacters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    private static func matches(_ text: String, _ allowed: Set<UInt8>, _ length: ClosedRange<Int>) -> Bool {
        length.contains(text.utf8.count) && text.utf8.allSatisfy(allowed.contains)
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let left = Array(a.utf8), right = Array(b.utf8)
        guard left.count == right.count else { return false }
        return zip(left, right).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

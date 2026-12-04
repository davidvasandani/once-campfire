import CryptoKit
import Foundation

/// Proof Key for Code Exchange (RFC 7636), S256. The verifier stays in the
/// app; only its hash travels through the browser.
enum PKCE {
    /// 32 random bytes as 43 base64url characters.
    static func makeVerifier() -> String {
        base64URL(randomBytes(32))
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// 16 random bytes as 22 base64url characters.
    static func makeState() -> String {
        base64URL(randomBytes(16))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }
}

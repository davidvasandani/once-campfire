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

    static func data(base64URL text: String) -> Data? {
        let base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4))
    }

    private static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }
}

/// Opens what the server sealed to a key this app made for one sign-in
/// (`Native::SealedBox` on the server): X25519 agreement, HKDF-SHA256, and
/// AES-256-GCM with the sign-in's state as associated data.
enum SealedBox {
    static let info = Data("campfire native access token".utf8)

    static func makeKey() -> Data {
        Curve25519.KeyAgreement.PrivateKey().rawRepresentation
    }

    /// The public half, as it is sent to the server.
    static func publicKey(for privateKey: Data) -> String? {
        (try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey))
            .map { PKCE.base64URL($0.publicKey.rawRepresentation) }
    }

    /// base64url(sender public key (32) || nonce (12) || ciphertext || tag (16)).
    static func open(_ box: String, with privateKey: Data, context: String) -> String? {
        guard let raw = PKCE.data(base64URL: box), raw.count > 32 + 12 + 16,
              let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey),
              let sender = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw.prefix(32)),
              let secret = try? key.sharedSecretFromKeyAgreement(with: sender),
              let sealed = try? AES.GCM.SealedBox(combined: raw.dropFirst(32))
        else { return nil }

        let symmetric = secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: raw.prefix(32) + key.publicKey.rawRepresentation,
            sharedInfo: info, outputByteCount: 32
        )
        guard let plain = try? AES.GCM.open(sealed, using: symmetric, authenticating: Data(context.utf8)) else { return nil }
        return String(data: plain, encoding: .utf8)
    }
}

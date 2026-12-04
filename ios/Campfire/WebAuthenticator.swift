import AuthenticationServices
import UIKit

enum WebAuthenticationError: Error, Equatable, Sendable {
    /// The person closed the browser sheet.
    case cancelled
    case failed
}

/// Opens a page in the system browser and returns the URL it finishes on.
@MainActor
protocol WebAuthenticating {
    func authenticate(url: URL, callbackScheme: String) async throws -> URL
}

/// `ASWebAuthenticationSession`, sharing Safari's cookies so an existing
/// Cloudflare Access or Campfire sign-in is reused. The app never sees those
/// cookies, the page or what is typed into it: only the final callback URL.
/// The session captures the callback itself, so the scheme is not registered
/// in Info.plist and no other app's registration can receive it.
@MainActor
final class SystemWebAuthenticator: NSObject, WebAuthenticating {
    private var session: ASWebAuthenticationSession?

    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        session?.cancel()

        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme(callbackScheme)) { callback, error in
                if let callback {
                    continuation.resume(returning: callback)
                } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: WebAuthenticationError.cancelled)
                } else {
                    continuation.resume(throwing: WebAuthenticationError.failed)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session

            if !session.start() {
                self.session = nil
                continuation.resume(throwing: WebAuthenticationError.failed)
            }
        }
    }
}

extension SystemWebAuthenticator: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.keyWindow ?? scene.map { ASPresentationAnchor(windowScene: $0) } ?? ASPresentationAnchor()
    }
}

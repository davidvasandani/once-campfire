import SafariServices
import SwiftUI

/// Presents a full-screen `SFSafariViewController` at the saved origin.
///
/// The Safari view is presented modally by UIKit, as Apple documents for
/// SFSafariViewController, rather than embedded as a child of a SwiftUI
/// `fullScreenCover`. Its Done button then dismisses it and calls
/// `safariViewControllerDidFinish`, which returns to the server screen.
///
/// What the delegate reports (iOS 18.6 Simulator): `didCompleteInitialLoad`
/// is `false` for a DNS failure or an untrusted certificate, but `true` for a
/// refused connection, which shows a blank page. "Couldn't load" on the
/// server screen is therefore a hint, and Safari's own page is the error.
///
/// Safari owns navigation, sign-in redirects, TLS and offline error pages,
/// pickers and downloads. The app observes only two delegate events. It does
/// not implement `initialLoadDidRedirectToURL`, so Access redirect query
/// strings are never seen, logged or stored (principles 13 and 23).
struct SafariPresenter: UIViewControllerRepresentable {
    /// Non-nil while the model is browsing.
    let url: URL?
    /// A new value means a new Safari view (Open or Retry).
    let session: UUID
    let onInitialLoad: @MainActor (Bool) -> Void
    let onDone: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> PresenterController {
        PresenterController()
    }

    func updateUIViewController(_ host: PresenterController, context: Context) {
        let coordinator = context.coordinator
        coordinator.onInitialLoad = onInitialLoad
        coordinator.onDone = onDone

        guard let url else {
            coordinator.presentedSession = nil
            host.dismissSafari()
            return
        }
        guard coordinator.presentedSession != session else { return }
        coordinator.presentedSession = session

        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        configuration.barCollapsingEnabled = true
        let safari = SFSafariViewController(url: url, configuration: configuration)
        safari.dismissButtonStyle = .done
        safari.modalPresentationStyle = .fullScreen
        safari.delegate = coordinator
        host.present(safari: safari)
    }

    /// The SDK's delegate protocol is not main-actor annotated, but UIKit
    /// calls it on the main thread; `@preconcurrency` checks that at runtime.
    @MainActor
    final class Coordinator: NSObject, @preconcurrency SFSafariViewControllerDelegate {
        var onInitialLoad: @MainActor (Bool) -> Void = { _ in }
        var onDone: @MainActor () -> Void = {}
        var presentedSession: UUID?

        func safariViewController(_ controller: SFSafariViewController, didCompleteInitialLoad didLoadSuccessfully: Bool) {
            onInitialLoad(didLoadSuccessfully)
        }

        func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            presentedSession = nil
            onDone()
        }
    }

    /// An invisible view controller that presents the Safari view once it is
    /// in a window (at launch with a saved server it is not yet).
    final class PresenterController: UIViewController {
        private var pending: SFSafariViewController?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            presentPendingIfReady()
        }

        func present(safari: SFSafariViewController) {
            pending = safari
            if let current = presentedViewController {
                current.dismiss(animated: false) { [weak self] in self?.presentPendingIfReady() }
            } else {
                presentPendingIfReady()
            }
        }

        func dismissSafari() {
            pending = nil
            if presentedViewController is SFSafariViewController {
                dismiss(animated: true)
            }
        }

        private func presentPendingIfReady() {
            guard let safari = pending, view.window != nil, presentedViewController == nil else { return }
            pending = nil
            present(safari, animated: true)
        }
    }
}

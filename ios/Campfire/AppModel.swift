import Foundation
import Observation

/// The app's whole native state machine (`data-model.md`). Every state either
/// has no origin or has one that passed `ServerAddress.parse`, and no state
/// carries raw input, URL query strings or page content.
@MainActor
@Observable
final class AppModel {
    enum State: Equatable {
        /// Address entry, with an optional fixed error.
        case addressPrompt(AddressError?)
        /// The Safari view is presented at the origin.
        case browsing(ServerOrigin)
        /// The native server screen after the Safari view's Done.
        case serverHome(ServerOrigin, loadFailed: Bool)
    }

    private(set) var state: State = .addressPrompt(nil)
    /// True while Forget is clearing website data. The UI disables actions.
    private(set) var isForgetting = false
    /// Changes when Forget finishes, or when Connect refuses an address that
    /// contains `@` (it may carry a username or password, whichever error
    /// is shown), so the prompt is rebuilt and drops the typed text instead
    /// of leaving it on screen and in the app switcher snapshot.
    private(set) var promptReset = UUID()
    /// Changes each time a new Safari view should be presented.
    private(set) var browsingSession = UUID()

    private let store: ServerStore
    private let clearer: any WebsiteDataClearing
    private var initialLoadFailed = false

    init(store: ServerStore, clearer: any WebsiteDataClearing) {
        self.store = store
        self.clearer = clearer
    }

    func launch() {
        if let origin = store.load() {
            startBrowsing(origin)
        } else if store.hasSavedValue {
            savedValueInvalid = true
            state = .addressPrompt(.storedAddressInvalid)
        } else {
            state = .addressPrompt(nil)
        }
    }

    func connect(_ text: String) {
        // Forget can run from the prompt; a Connect during it would be saved
        // and then deleted when Forget resumes.
        guard case .addressPrompt = state, !isForgetting else { return }
        switch ServerAddress.parse(text) {
        case .success(let origin):
            store.save(origin)
            savedValueInvalid = false
            changingFrom = nil
            startBrowsing(origin)
        case .failure(let error):
            state = .addressPrompt(error)
            // A draft with `@` may hold a password, even when another check
            // (such as `http://`) failed first. Other rejected drafts stay,
            // so a typo can be corrected.
            if text.utf8.contains(UInt8(ascii: "@")) { promptReset = UUID() }
        }
    }

    /// From the Safari view delegate. Reported only for the initial URL.
    func initialLoad(success: Bool) {
        guard case .browsing = state else { return }
        initialLoadFailed = !success
    }

    /// The Safari view's Done, or any other dismissal of the cover.
    func safariDone() {
        guard case .browsing(let origin) = state else { return }
        state = .serverHome(origin, loadFailed: initialLoadFailed)
    }

    func open() {
        guard case .serverHome(let origin, _) = state, !isForgetting else { return }
        startBrowsing(origin)
    }

    func retry() {
        open()
    }

    /// Back to the prompt. The saved origin stays until the next valid
    /// connect, and website data is not cleared (Forget is the reset).
    func changeServer() {
        guard case .serverHome(let origin, let loadFailed) = state, !isForgetting else { return }
        changingFrom = (origin, loadFailed)
        state = .addressPrompt(nil)
    }

    /// The server screen that Change server left, kept so the prompt can
    /// offer Cancel. Cleared by a valid connect or Forget.
    private var changingFrom: (origin: ServerOrigin, loadFailed: Bool)?

    /// True on a prompt opened by Change server.
    var canCancelChange: Bool {
        guard case .addressPrompt = state else { return false }
        return changingFrom != nil
    }

    /// Cancel on that prompt: back to the same server screen. Nothing is
    /// saved or cleared.
    func cancelChange() {
        guard case .addressPrompt = state, !isForgetting, let from = changingFrom else { return }
        changingFrom = nil
        state = .serverHome(from.origin, loadFailed: from.loadFailed)
    }

    /// True on the prompt while a saved value exists that no longer
    /// validates. Forget is then offered there, so the member can reset
    /// without first connecting to some other server.
    var canForgetFromPrompt: Bool {
        guard case .addressPrompt = state else { return false }
        return savedValueInvalid
    }

    /// Set at launch when the saved value no longer validates; cleared once
    /// a valid connect replaces it or Forget removes it.
    private var savedValueInvalid = false

    /// Clear website data first, then the saved origin. If the app dies in
    /// between, the origin is still saved and Forget can be repeated.
    /// Allowed on the server screen, or on the prompt for an invalid saved
    /// value (`canForgetFromPrompt`).
    func forget() async {
        let allowed: Bool
        switch state {
        case .serverHome: allowed = true
        case .addressPrompt: allowed = canForgetFromPrompt
        case .browsing: allowed = false
        }
        guard allowed, !isForgetting else { return }
        isForgetting = true
        await clearer.clearWebsiteData()
        store.clear()
        savedValueInvalid = false
        changingFrom = nil
        promptReset = UUID()
        isForgetting = false
        state = .addressPrompt(nil)
    }

    private func startBrowsing(_ origin: ServerOrigin) {
        initialLoadFailed = false
        browsingSession = UUID()
        state = .browsing(origin)
    }
}

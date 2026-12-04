import Foundation
import Observation

/// What a signed-in session consists of. Dropped whole on sign-out.
@MainActor
final class ChatSession {
    let origin: ServerOrigin
    let api: CampfireAPI
    let cable: CableClient
    let rooms: RoomListModel

    /// Reports that this session, and not whichever one is current by the
    /// time a late answer arrives, has ended.
    private let onSessionExpired: @MainActor () -> Void

    init(origin: ServerOrigin, api: CampfireAPI, sockets: any WebSocketTransport, onSessionExpired: @escaping @MainActor () -> Void) {
        self.origin = origin
        self.api = api
        self.onSessionExpired = onSessionExpired
        cable = CableClient(api: api, transport: sockets)
        rooms = RoomListModel(api: api, onSessionExpired: onSessionExpired)
    }

    func conversation(for room: Room) -> ConversationModel {
        ConversationModel(room: room, api: api, cable: cable, onSessionExpired: onSessionExpired) { [rooms] roomID in
            rooms.remove(roomID)
        }
    }
}

/// The app's state machine. Every state either has no origin or has one
/// that passed `ServerAddress.parse`. No state carries raw input, a URL
/// query string, a code or a token.
@MainActor
@Observable
final class AppModel {
    enum State: Equatable {
        /// Address entry, with an optional fixed error.
        case addressPrompt(AddressError?)
        /// A server is chosen and this device has no session for it.
        case signedOut(ServerOrigin, Notice?)
        /// The system browser is open, or its answer is being exchanged.
        case signingIn(ServerOrigin)
        /// The native chat.
        case signedIn(ServerOrigin)
    }

    /// Why the signed-out screen is showing, in fixed words.
    enum Notice: Equatable, CaseIterable {
        case sessionExpired
        case signInFailed
        case unsupportedServer
        case offline
        case notStored
        case signedOutHereOnly

        var message: String {
            switch self {
            case .sessionExpired: "Your session has ended. Sign in again."
            case .signInFailed: "Sign-in didn't complete. Try again."
            case .unsupportedServer: "This server doesn't support the Campfire app yet."
            case .offline: "Couldn't reach the server. Check your connection and try again."
            case .notStored: "Couldn't save your sign-in on this device. Try again."
            case .signedOutHereOnly: "Signed out on this device. The server couldn't be reached to end the session there; changing your password ends it."
            }
        }
    }

    private(set) var state: State = .addressPrompt(nil)
    private(set) var session: ChatSession?
    /// Who is signed in, once the server has said. For display only.
    private(set) var identity: Identity?
    /// True while Forget or Sign out is ending the session. The UI disables actions.
    private(set) var isForgetting = false
    /// Changes when Forget finishes, or when Connect refuses an address that
    /// contains `@` (it may carry a username or password, whichever error
    /// is shown), so the prompt is rebuilt and drops the typed text instead
    /// of leaving it on screen and in the app switcher snapshot.
    private(set) var promptReset = UUID()

    private let store: ServerStore
    private let credentials: any CredentialStoring
    private let authenticator: any WebAuthenticating
    private let http: any HTTPTransport
    private let sockets: any WebSocketTransport
    private let deviceName: String
    private let userAgent: String

    init(
        store: ServerStore,
        credentials: any CredentialStoring,
        authenticator: any WebAuthenticating,
        http: any HTTPTransport,
        sockets: any WebSocketTransport,
        deviceName: String = "iPhone",
        userAgent: String = "Campfire iOS"
    ) {
        self.store = store
        self.credentials = credentials
        self.authenticator = authenticator
        self.http = http
        self.sockets = sockets
        self.deviceName = deviceName
        self.userAgent = userAgent
    }

    func launch() {
        if let origin = store.load() {
            if let credential = credentials.load(for: origin) {
                begin(origin, credential, identity: nil)
            } else {
                state = .signedOut(origin, nil)
            }
        } else if store.hasSavedValue {
            savedValueInvalid = true
            state = .addressPrompt(.storedAddressInvalid)
        } else {
            state = .addressPrompt(nil)
        }
    }

    /// Saves a valid address and goes straight on to sign-in.
    func connect(_ text: String) async {
        // Forget can run from the prompt; a Connect during it would be saved
        // and then deleted when Forget resumes.
        guard case .addressPrompt = state, !isForgetting else { return }
        switch ServerAddress.parse(text) {
        case .success(let origin):
            store.save(origin)
            savedValueInvalid = false
            changingFrom = nil
            if let credential = credentials.load(for: origin) {
                begin(origin, credential, identity: nil)
            } else {
                state = .signedOut(origin, nil)
                await signIn()
            }
        case .failure(let error):
            state = .addressPrompt(error)
            // A draft with `@` may hold a password, even when another check
            // (such as `http://`) failed first. Other rejected drafts stay,
            // so a typo can be corrected.
            if text.utf8.contains(UInt8(ascii: "@")) { promptReset = UUID() }
        }
    }

    /// Opens the server's sign-in in the system browser and trades its
    /// answer for a session. Closing the browser returns to the signed-out
    /// screen with nothing changed.
    func signIn() async {
        guard case .signedOut(let origin, _) = state, !isForgetting else { return }
        state = .signingIn(origin)
        let api = api(for: origin, credential: nil)

        // A server without the app's endpoints would only show its 404 page
        // in the browser, so that is found out first.
        do {
            _ = try await api.identity()
        } catch APIError.unsupportedServer {
            return finishSignIn(origin, .unsupportedServer)
        } catch APIError.offline {
            return finishSignIn(origin, .offline)
        } catch {
            // Not signed in, as expected, or stopped by Cloudflare Access.
        }
        guard state == .signingIn(origin) else { return }

        let request = SignInHandoff.makeRequest(origin: origin, deviceName: deviceName)
        let callback: URL
        do {
            callback = try await authenticator.authenticate(url: request.url, callbackScheme: SignInHandoff.callbackScheme)
        } catch WebAuthenticationError.cancelled {
            return finishSignIn(origin, nil)
        } catch {
            return finishSignIn(origin, .signInFailed)
        }
        guard state == .signingIn(origin) else { return }

        let grant: SignInGrant
        switch SignInHandoff.grant(from: callback, for: request) {
        case .success(let value): grant = value
        case .failure(.denied): return finishSignIn(origin, nil)
        case .failure(.invalid): return finishSignIn(origin, .signInFailed)
        }

        do {
            let (credential, identity) = try await api.exchange(grant: grant, verifier: request.verifier)
            guard state == .signingIn(origin) else {
                // Signed out or forgotten meanwhile: the new session isn't kept.
                try? await api.with(credential).signOut()
                return
            }
            guard credentials.save(credential, for: origin) else {
                try? await api.with(credential).signOut()
                return finishSignIn(origin, .notStored)
            }
            begin(origin, credential, identity: identity)
        } catch APIError.offline {
            finishSignIn(origin, .offline)
        } catch APIError.unsupportedServer {
            finishSignIn(origin, .unsupportedServer)
        } catch {
            finishSignIn(origin, .signInFailed)
        }
    }

    /// The server, or Cloudflare Access in front of it, no longer accepts
    /// the session. The credential is useless and is removed.
    func sessionExpired() {
        if let credential = session?.api.credential { sessionExpired(credential) }
    }

    /// A request made under `credential` was refused. Ignored when that is
    /// no longer the session in use: the answer was late, and the person
    /// has signed in again since.
    func sessionExpired(_ credential: Credential) {
        guard case .signedIn(let origin) = state, session?.api.credential == credential else { return }
        end(origin)
        state = .signedOut(origin, .sessionExpired)
    }

    /// Revokes the session on the server, then removes it from this device.
    /// It is removed here even when the server can't be reached, and the
    /// person is told that the server still holds it.
    func signOut() async {
        guard case .signedIn(let origin) = state, !isForgetting else { return }
        isForgetting = true
        let revoked = await revoke()
        end(origin)
        isForgetting = false
        state = .signedOut(origin, revoked ? nil : .signedOutHereOnly)
    }

    /// True when the server no longer has the session: it ended it now, or
    /// says it was already gone.
    private func revoke() async -> Bool {
        guard let api = session?.api else { return true }
        do {
            try await api.signOut()
            return true
        } catch APIError.sessionExpired {
            return true
        } catch {
            return false
        }
    }

    /// Loads who is signed in, for the account screen.
    func loadIdentity() async {
        guard identity == nil, let api = session?.api else { return }
        do {
            let loaded = try await api.identity()
            if session?.api.credential == api.credential { identity = loaded }
        } catch APIError.sessionExpired {
            if let credential = api.credential { sessionExpired(credential) }
        } catch {}
    }

    /// Back to the prompt from the signed-out screen. The saved origin stays
    /// until the next valid connect.
    func changeServer() {
        guard case .signedOut(let origin, let notice) = state, !isForgetting else { return }
        changingFrom = (origin, notice)
        state = .addressPrompt(nil)
    }

    /// The signed-out screen that Change server left, kept so the prompt can
    /// offer Cancel. Cleared by a valid connect or Forget.
    private var changingFrom: (origin: ServerOrigin, notice: Notice?)?

    /// True on a prompt opened by Change server.
    var canCancelChange: Bool {
        guard case .addressPrompt = state else { return false }
        return changingFrom != nil
    }

    /// Cancel on that prompt: back to the same screen. Nothing is saved or
    /// cleared.
    func cancelChange() {
        guard case .addressPrompt = state, !isForgetting, let from = changingFrom else { return }
        changingFrom = nil
        state = .signedOut(from.origin, from.notice)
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

    /// Signs out, if signed in, and removes the saved address. Allowed on
    /// the signed-in and signed-out screens, or on the prompt for an invalid
    /// saved value (`canForgetFromPrompt`).
    func forget() async {
        let origin: ServerOrigin?
        switch state {
        case .signedIn(let value), .signedOut(let value, _): origin = value
        case .addressPrompt:
            guard canForgetFromPrompt else { return }
            origin = nil
        case .signingIn: return
        }
        guard !isForgetting else { return }
        isForgetting = true
        if let origin {
            try? await session?.api.signOut()
            end(origin)
        }
        store.clear()
        savedValueInvalid = false
        changingFrom = nil
        promptReset = UUID()
        isForgetting = false
        state = .addressPrompt(nil)
    }

    private func api(for origin: ServerOrigin, credential: Credential?) -> CampfireAPI {
        CampfireAPI(origin: origin, transport: http, credential: credential, userAgent: userAgent)
    }

    private func begin(_ origin: ServerOrigin, _ credential: Credential, identity: Identity?) {
        self.identity = identity
        session = ChatSession(origin: origin, api: api(for: origin, credential: credential), sockets: sockets) { [weak self] in
            self?.sessionExpired(credential)
        }
        state = .signedIn(origin)
    }

    private func end(_ origin: ServerOrigin) {
        credentials.delete(for: origin)
        session = nil
        identity = nil
    }

    private func finishSignIn(_ origin: ServerOrigin, _ notice: Notice?) {
        guard state == .signingIn(origin) else { return }
        state = .signedOut(origin, notice)
    }
}

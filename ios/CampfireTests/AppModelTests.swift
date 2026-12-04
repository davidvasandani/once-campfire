import XCTest
@testable import Campfire

@MainActor
final class AppModelTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var store: ServerStore!
    private var credentials: MemoryCredentialStore!
    private var authenticator: StubAuthenticator!
    private var http: StubHTTP!
    private var model: AppModel!

    private let origin = Fixture.origin
    private let code = "c29tZS1yYW5kb20tY29kZS12YWx1ZS0wMTIzNDU2Nzg5"

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "AppModelTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        store = ServerStore(defaults: defaults)
        credentials = MemoryCredentialStore()
        authenticator = StubAuthenticator()
        http = StubHTTP { [unowned self] request in self.server(request) }
        model = AppModel(
            store: store, credentials: credentials, authenticator: authenticator,
            http: http, sockets: StubSockets(), deviceName: "Ann's iPhone", userAgent: "Campfire iOS/test"
        )
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    /// A server with the app's endpoints, where any code is good.
    private nonisolated func server(_ request: URLRequest) -> StubHTTP.Reply {
        switch request.route {
        case "GET /native/session":
            request.value(forHTTPHeaderField: "Authorization") == nil
                ? .error("unauthorized", status: 401)
                : .json(["user": ["id": 2, "name": "Ann"], "account": ["name": "Example"]])
        case "POST /native/session":
            .json(["token": "issuedtoken0123456789", "user": ["id": 2, "name": "Ann"], "account": ["name": "Example"]], status: 201)
        case "DELETE /native/session":
            StubHTTP.Reply(status: 204)
        case "GET /native/rooms":
            .json(["rooms": []])
        default:
            .error("room_not_found", status: 404)
        }
    }

    /// The browser, with the person choosing Allow. Behind Access, the
    /// server seals the token to the key the app sent.
    private func allow(accessToken: String? = nil) {
        authenticator.answer = { [code] url in
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            let state = query.first { $0.name == "state" }!.value!
            var callback = "campfire://native-authorization?code=\(code)&state=\(state)"
            if let accessToken {
                let key = query.first { $0.name == "access_key" }!.value!
                callback += "&access_token_box=\(TestSealer.seal(accessToken, to: key, context: state))"
            }
            return URL(string: callback)!
        }
    }

    private func signedIn() async {
        allow()
        await model.connect("https://chat.example.com")
        XCTAssertEqual(model.state, .signedIn(origin))
    }

    private var routes: [String] { http.requests.map(\.route) }

    // MARK: Launch

    func testLaunchWithNothingSavedShowsThePrompt() {
        model.launch()

        XCTAssertEqual(model.state, .addressPrompt(nil))
        XCTAssertFalse(model.canForgetFromPrompt)
        XCTAssertFalse(model.canCancelChange)
    }

    func testLaunchWithAServerButNoSessionIsSignedOut() {
        store.save(origin)

        model.launch()

        XCTAssertEqual(model.state, .signedOut(origin, nil))
        XCTAssertNil(model.session)
        XCTAssertEqual(authenticator.opened, [], "the browser opens only when asked")
    }

    func testLaunchWithASessionRestoresItWithoutTheBrowserOrTheNetwork() {
        store.save(origin)
        credentials.save(Fixture.credential, for: origin)

        model.launch()

        XCTAssertEqual(model.state, .signedIn(origin))
        XCTAssertEqual(model.session?.api.credential, Fixture.credential)
        XCTAssertEqual(authenticator.opened, [])
        XCTAssertEqual(http.requests.count, 0)
    }

    func testLaunchWithAnInvalidSavedValueOffersForget() async {
        defaults.set("http://chat.example.com", forKey: ServerStore.key)

        model.launch()
        XCTAssertEqual(model.state, .addressPrompt(.storedAddressInvalid))
        XCTAssertTrue(model.canForgetFromPrompt)

        await model.forget()
        XCTAssertEqual(model.state, .addressPrompt(nil))
        XCTAssertNil(defaults.object(forKey: ServerStore.key))
        XCTAssertFalse(model.canForgetFromPrompt)
    }

    // MARK: Connect

    func testConnectRefusesAnInvalidAddressWithAFixedError() async {
        await model.connect("http://chat.example.com")

        XCTAssertEqual(model.state, .addressPrompt(.notHTTPS))
        XCTAssertNil(defaults.object(forKey: ServerStore.key))
        XCTAssertEqual(http.requests.count, 0)
    }

    func testRefusedAddressWithCredentialsResetsThePrompt() async {
        let before = model.promptReset

        await model.connect("https://alice:hunter2@chat.example.com")
        XCTAssertNotEqual(model.promptReset, before)

        let after = model.promptReset
        await model.connect("chat.example.com")
        XCTAssertEqual(model.promptReset, after, "a draft without @ stays for correction")
    }

    // MARK: Sign in

    func testConnectSignsInThroughTheBrowserAndLandsInChat() async throws {
        allow()

        await model.connect("https://chat.example.com")

        XCTAssertEqual(model.state, .signedIn(origin))
        XCTAssertEqual(store.load(), origin)
        XCTAssertEqual(credentials.load(for: origin), Credential(sessionToken: "issuedtoken0123456789", accessToken: nil))
        XCTAssertEqual(model.identity?.user.name, "Ann")
        XCTAssertEqual(routes, ["GET /native/session", "POST /native/session"])

        // The browser saw the challenge; only the exchange saw the verifier.
        let opened = try XCTUnwrap(authenticator.opened.first)
        let query = Dictionary(uniqueKeysWithValues: URLComponents(url: opened, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
        let exchange = http.requests[1].jsonBody
        let verifier = try XCTUnwrap(exchange["code_verifier"] as? String)
        XCTAssertEqual(opened.path, "/native/authorization/new")
        XCTAssertEqual(query["code_challenge"], PKCE.challenge(for: verifier))
        XCTAssertEqual(query["device_name"], "Ann's iPhone")
        XCTAssertEqual(exchange["code"] as? String, code)
        XCTAssertFalse(opened.absoluteString.contains(verifier))
        XCTAssertEqual(http.requests[1].value(forHTTPHeaderField: "User-Agent"), "Campfire iOS/test")
    }

    func testTheAccessTokenFromTheBrowserIsUsedAndKept() async {
        allow(accessToken: Fixture.accessToken)

        await model.connect("https://chat.example.com")

        XCTAssertEqual(http.requests[1].value(forHTTPHeaderField: "cf-access-token"), Fixture.accessToken)
        XCTAssertEqual(credentials.load(for: origin)?.accessToken, Fixture.accessToken)
        XCTAssertEqual(model.session?.api.headers()["cf-access-token"], Fixture.accessToken)
    }

    func testClosingTheBrowserReturnsToAUsableSignedOutScreen() async {
        authenticator.answer = { _ in throw WebAuthenticationError.cancelled }

        await model.connect("https://chat.example.com")

        XCTAssertEqual(model.state, .signedOut(origin, nil))
        XCTAssertNil(credentials.load(for: origin))
        XCTAssertEqual(routes, ["GET /native/session"])

        // Sign in works from there.
        allow()
        await model.signIn()
        XCTAssertEqual(model.state, .signedIn(origin))
    }

    func testCancelOnTheServerPageIsNotAnError() async {
        authenticator.answer = { url in
            let state = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "state" }!.value!
            return URL(string: "campfire://native-authorization?error=access_denied&state=\(state)")!
        }

        await model.connect("https://chat.example.com")

        XCTAssertEqual(model.state, .signedOut(origin, nil))
    }

    func testAnAnswerForAnotherRequestIsRefusedBeforeAnyExchange() async {
        authenticator.answer = { [code] _ in
            URL(string: "campfire://native-authorization?code=\(code)&state=someone-elses-state-0123")!
        }

        await model.connect("https://chat.example.com")

        XCTAssertEqual(model.state, .signedOut(origin, .signInFailed))
        XCTAssertFalse(routes.contains("POST /native/session"))
        XCTAssertNil(credentials.load(for: origin))
    }

    func testARefusedCodeFailsSignIn() async {
        allow()
        http.handle { request in
            request.httpMethod == "POST" ? .error("invalid_grant", status: 401) : .error("unauthorized", status: 401)
        }

        await model.connect("https://chat.example.com")

        XCTAssertEqual(model.state, .signedOut(origin, .signInFailed))
        XCTAssertNil(credentials.load(for: origin))
    }

    func testAServerWithoutTheAppEndpointsIsNamedAndTheBrowserStaysShut() async {
        http.handle { _ in StubHTTP.Reply(status: 404, body: Data("<html>".utf8)) }

        await model.connect("https://chat.example.com")

        XCTAssertEqual(model.state, .signedOut(origin, .unsupportedServer))
        XCTAssertEqual(authenticator.opened, [])
    }

    func testAnUnreachableServerIsNamedAndTheBrowserStaysShut() async {
        http.handle { _ in throw URLError(.cannotFindHost) }

        await model.connect("https://chat.example.com")

        XCTAssertEqual(model.state, .signedOut(origin, .offline))
        XCTAssertEqual(authenticator.opened, [])
    }

    func testBehindAccessTheProbeIsTurnedAwayAndTheBrowserStillOpens() async {
        allow(accessToken: Fixture.accessToken)
        http.handle { [unowned self] request in
            request.value(forHTTPHeaderField: "cf-access-token") == nil
                ? StubHTTP.Reply(status: 302, headers: ["Location": "https://team.cloudflareaccess.com/"])
                : self.server(request)
        }

        await model.connect("https://chat.example.com")

        XCTAssertEqual(model.state, .signedIn(origin))
    }

    func testASessionThatCannotBeStoredIsRevokedAgain() async {
        allow()
        credentials.refusesSave = true

        await model.connect("https://chat.example.com")

        XCTAssertEqual(model.state, .signedOut(origin, .notStored))
        XCTAssertEqual(routes.last, "DELETE /native/session")
        XCTAssertEqual(http.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer issuedtoken0123456789")
    }

    func testConnectingToAServerWithASavedSessionSkipsTheBrowser() async {
        credentials.save(Fixture.credential, for: origin)

        await model.connect("https://chat.example.com")

        XCTAssertEqual(model.state, .signedIn(origin))
        XCTAssertEqual(authenticator.opened, [])
    }

    // MARK: Session end

    func testSignOutRevokesOnTheServerAndClearsTheDevice() async {
        await signedIn()

        await model.signOut()

        XCTAssertEqual(model.state, .signedOut(origin, nil))
        XCTAssertNil(credentials.load(for: origin))
        XCTAssertNil(model.session)
        XCTAssertNil(model.identity)
        XCTAssertEqual(routes.last, "DELETE /native/session")
        XCTAssertEqual(http.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer issuedtoken0123456789")
        XCTAssertEqual(store.load(), origin, "the server stays selected")
    }

    func testSignOutClearsTheDeviceEvenWhenTheServerIsUnreachable() async {
        await signedIn()
        http.handle { _ in throw URLError(.notConnectedToInternet) }

        await model.signOut()

        XCTAssertEqual(model.state, .signedOut(origin, .signedOutHereOnly))
        XCTAssertNil(credentials.load(for: origin))
    }

    func testSignOutOfASessionTheServerAlreadyEndedIsAPlainSignOut() async {
        await signedIn()
        http.handle { _ in .error("unauthorized", status: 401) }

        await model.signOut()

        XCTAssertEqual(model.state, .signedOut(origin, nil))
    }

    func testSignOutTurnedAwayByAccessSaysTheServerStillHasTheSession() async {
        await signedIn()
        http.handle { _ in StubHTTP.Reply(status: 302, headers: ["Location": "https://team.cloudflareaccess.com/"]) }

        await model.signOut()

        XCTAssertEqual(model.state, .signedOut(origin, .signedOutHereOnly))
        XCTAssertNil(credentials.load(for: origin))
    }

    func testAnExpiredSessionClearsTheCredentialAndAsksForSignIn() async {
        await signedIn()

        model.sessionExpired()

        XCTAssertEqual(model.state, .signedOut(origin, .sessionExpired))
        XCTAssertNil(credentials.load(for: origin))
        XCTAssertNil(model.session)
    }

    func testTheRoomListReportingAnExpiredSessionEndsIt() async {
        await signedIn()
        http.handle { _ in .error("unauthorized", status: 401) }

        await model.session?.rooms.load()

        XCTAssertEqual(model.state, .signedOut(origin, .sessionExpired))
    }

    func testALateRefusalForAnEarlierSessionLeavesTheNewOneAlone() async {
        await signedIn()
        let earlier = model.session!
        await model.signOut()
        http.handle { [unowned self] request in
            request.route == "POST /native/session"
                ? .json(["token": "secondtoken0123456789", "user": ["id": 2, "name": "Ann"], "account": ["name": "Example"]], status: 201)
                : self.server(request)
        }
        await model.signIn()
        XCTAssertEqual(model.state, .signedIn(origin))

        // A refresh the first session started is answered only now.
        http.handle { _ in .error("unauthorized", status: 401) }
        await earlier.rooms.load()

        XCTAssertEqual(model.state, .signedIn(origin))
        XCTAssertEqual(credentials.load(for: origin)?.sessionToken, "secondtoken0123456789")
    }

    func testRelaunchAfterSignOutStaysSignedOut() async {
        await signedIn()
        await model.signOut()

        let relaunched = AppModel(store: store, credentials: credentials, authenticator: authenticator, http: http, sockets: StubSockets())
        relaunched.launch()

        XCTAssertEqual(relaunched.state, .signedOut(origin, nil))
    }

    func testForgetWhileSignedInRevokesAndRemovesTheServer() async {
        await signedIn()

        await model.forget()

        XCTAssertEqual(model.state, .addressPrompt(nil))
        XCTAssertNil(store.load())
        XCTAssertNil(credentials.load(for: origin))
        XCTAssertEqual(routes.last, "DELETE /native/session")
    }

    func testForgetWhileSignedOutRemovesTheServer() async {
        store.save(origin)
        model.launch()

        await model.forget()

        XCTAssertEqual(model.state, .addressPrompt(nil))
        XCTAssertNil(store.load())
        XCTAssertEqual(http.requests.count, 0)
    }

    func testIdentityLoadsForARestoredSession() async {
        store.save(origin)
        credentials.save(Fixture.credential, for: origin)
        model.launch()
        XCTAssertNil(model.identity)

        await model.loadIdentity()

        XCTAssertEqual(model.identity?.user.name, "Ann")
    }

    // MARK: Change server

    func testChangeServerCanBeCancelled() {
        store.save(origin)
        model.launch()

        model.changeServer()
        XCTAssertEqual(model.state, .addressPrompt(nil))
        XCTAssertTrue(model.canCancelChange)

        model.cancelChange()
        XCTAssertEqual(model.state, .signedOut(origin, nil))
        XCTAssertEqual(store.load(), origin)
    }

    func testChangeServerKeepsTheOldAddressUntilAValidConnect() async throws {
        store.save(origin)
        model.launch()
        model.changeServer()

        await model.connect("nonsense address")
        XCTAssertEqual(store.load(), origin)

        allow()
        await model.connect("https://other.example.com")
        let other = try ServerAddress.parse("https://other.example.com").get()
        XCTAssertEqual(model.state, .signedIn(other))
        XCTAssertEqual(store.load(), other)
        XCTAssertFalse(model.canCancelChange)
    }

    func testNoticesAreFixedWords() {
        for notice in AppModel.Notice.allCases {
            XCTAssertFalse(notice.message.isEmpty)
            XCTAssertFalse(notice.message.contains("chat.example.com"))
        }
    }
}

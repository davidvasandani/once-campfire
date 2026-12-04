import XCTest
@testable import Campfire

final class CampfireAPITests: XCTestCase {
    private var http: StubHTTP!
    private var api: CampfireAPI!

    override func setUp() {
        super.setUp()
        http = StubHTTP()
        api = CampfireAPI(origin: Fixture.origin, transport: http, credential: Fixture.credential, userAgent: "Campfire iOS/1.1 (iPhone)")
    }

    func testRequestsCarryTheBearerTokenAndNoAccessHeaderWithoutAccess() async throws {
        http.handle { _ in .json(["rooms": []]) }

        _ = try await api.rooms()

        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://chat.example.com/native/rooms")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(Fixture.credential.sessionToken)")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Campfire iOS/1.1 (iPhone)")
        XCTAssertNil(request.value(forHTTPHeaderField: "cf-access-token"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertFalse(request.httpShouldHandleCookies)
    }

    func testRequestsCarryTheAccessTokenBehindAccess() async throws {
        http.handle { _ in .json(["rooms": []]) }
        api = api.with(Credential(sessionToken: "abc", accessToken: Fixture.accessToken))

        _ = try await api.rooms()

        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "cf-access-token"), Fixture.accessToken)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "CF_Authorization=\(Fixture.accessToken)")
    }

    func testTransportKeepsNoCookiesCacheOrCredentials() {
        let configuration = URLSessionTransport.configuration()

        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertNil(configuration.urlCache)
        XCTAssertNil(configuration.urlCredentialStorage)
    }

    func testDecodesRooms() async throws {
        http.handle { _ in
            .json(["rooms": [
                ["id": 1, "name": "All Talk", "kind": "closed", "unread": true, "updated_at": "2026-12-04T10:00:00.250Z"],
                ["id": 2, "name": "Jason", "kind": "direct", "unread": false, "updated_at": "2026-12-04T09:00:00.000Z"],
            ]])
        }

        let rooms = try await api.rooms()

        XCTAssertEqual(rooms.map(\.name), ["All Talk", "Jason"])
        XCTAssertEqual(rooms.map(\.isDirect), [false, true])
        XCTAssertEqual(rooms.map(\.unread), [true, false])
        XCTAssertEqual(rooms[0].updatedAt.timeIntervalSince1970, 1_796_378_400.25, accuracy: 0.001)
    }

    func testDecodesMessagesAndAsksForPages() async throws {
        http.handle { _ in
            var withFile = Fixture.message(8)
            withFile["attachment"] = ["filename": "moon.jpg"]
            return .json(["messages": [Fixture.message(7, body: "hello"), withFile]])
        }

        let messages = try await api.messages(roomID: 1)
        _ = try await api.messages(roomID: 1, page: .before(7))
        _ = try await api.messages(roomID: 1, page: .after(8))

        XCTAssertEqual(messages.map(\.id), [7, 8])
        XCTAssertEqual(messages[0].body.plainText, "hello")
        XCTAssertEqual(messages[0].creator, ChatUser(id: 2, name: "Ann"))
        XCTAssertEqual(messages[0].clientMessageId, "client-7")
        XCTAssertNil(messages[0].attachment)
        XCTAssertEqual(messages[1].attachment?.filename, "moon.jpg")
        XCTAssertEqual(http.requests.map(\.route), [
            "GET /native/rooms/1/messages", "GET /native/rooms/1/messages?before=7", "GET /native/rooms/1/messages?after=8",
        ])
    }

    func testSendPostsTheTextAndClientID() async throws {
        http.handle { _ in .json(Fixture.message(9, body: "hi <b>", clientID: "abc-123"), status: 201) }

        let message = try await api.send(roomID: 1, body: "hi <b>", clientMessageID: "abc-123")

        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.route, "POST /native/rooms/1/messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.jsonBody["message"] as? [String: String], ["body": "hi <b>", "client_message_id": "abc-123"])
        XCTAssertEqual(message.id, 9)
    }

    func testExchangeSendsCodeVerifierAndAccessTokenButNoBearer() async throws {
        http.handle { _ in .json(["token": "newtoken", "user": ["id": 2, "name": "Ann"], "account": ["name": "Example"]], status: 201) }

        let (credential, identity) = try await api.with(nil).exchange(
            grant: SignInGrant(code: "the-code", accessToken: Fixture.accessToken), verifier: "the-verifier"
        )

        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.route, "POST /native/session")
        XCTAssertEqual(request.jsonBody as? [String: String], ["code": "the-code", "code_verifier": "the-verifier"])
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "cf-access-token"), Fixture.accessToken)
        XCTAssertEqual(credential, Credential(sessionToken: "newtoken", accessToken: Fixture.accessToken))
        XCTAssertEqual(identity.user.name, "Ann")
        XCTAssertEqual(identity.account.name, "Example")
    }

    func testSignOutDeletesTheSession() async throws {
        http.handle { _ in StubHTTP.Reply(status: 204) }

        try await api.signOut()

        XCTAssertEqual(http.requests.map(\.route), ["DELETE /native/session"])
    }

    func testSignOutCountsTheServerSayingTheSessionIsAlreadyGone() async throws {
        http.handle { _ in .error("unauthorized", status: 401) }

        try await api.signOut()
    }

    func testSignOutTurnedAwayBeforeTheServerIsNotASignOut() async {
        let denials = [
            StubHTTP.Reply(status: 302, headers: ["Location": "https://team.cloudflareaccess.com/cdn-cgi/access/login"]),
            StubHTTP.Reply(status: 403, body: Data("<html>Forbidden</html>".utf8)),
            // A proxy's own JSON refusal is not the server's.
            StubHTTP.Reply.error("forbidden", status: 401),
            StubHTTP.Reply.error("unauthorized", status: 403),
            StubHTTP.Reply(status: 502),
        ]
        for reply in denials {
            http.handle { _ in reply }
            do {
                try await api.signOut()
                XCTFail("status \(reply.status) is not a sign-out")
            } catch {
                XCTAssertNotNil(error as? APIError)
            }
        }
    }

    func testErrorMapping() async {
        let html = StubHTTP.Reply(status: 404, body: Data("<html>Not found</html>".utf8))
        let cases: [(StubHTTP.Reply, APIError)] = [
            (.error("unauthorized", status: 401), .sessionExpired),
            // Cloudflare Access: a redirect to its sign-in, or a bare refusal.
            (StubHTTP.Reply(status: 302, headers: ["Location": "https://team.cloudflareaccess.com/cdn-cgi/access/login"]), .sessionExpired),
            (StubHTTP.Reply(status: 401, body: Data("unauthorized".utf8)), .sessionExpired),
            (StubHTTP.Reply(status: 403, body: Data("<html>Forbidden</html>".utf8)), .sessionExpired),
            (.error("room_not_found", status: 404), .roomNotFound),
            (.error("message_not_found", status: 404), .messageNotFound),
            (html, .unsupportedServer),
            (.error("invalid_message", status: 422), .invalidMessage),
            (.error("too_many_requests", status: 429), .rateLimited),
            (StubHTTP.Reply(status: 502, body: Data("Campfire unavailable".utf8)), .server),
            (StubHTTP.Reply(status: 200, body: Data("not json".utf8)), .server),
        ]

        for (reply, expected) in cases {
            http.handle { _ in reply }
            do {
                _ = try await api.messages(roomID: 1)
                XCTFail("expected \(expected)")
            } catch {
                XCTAssertEqual(error as? APIError, expected, "status \(reply.status)")
            }
        }
    }

    func testExchangeRefusalIsNotAnExpiredSession() async {
        for reply in [StubHTTP.Reply.error("invalid_grant", status: 401), StubHTTP.Reply(status: 302)] {
            http.handle { _ in reply }
            do {
                _ = try await api.exchange(grant: SignInGrant(code: "c", accessToken: nil), verifier: "v")
                XCTFail("expected a refusal")
            } catch {
                XCTAssertEqual(error as? APIError, .signInRefused)
            }
        }
    }

    func testNetworkFailureIsOffline() async {
        http.handle { _ in throw URLError(.notConnectedToInternet) }

        do {
            _ = try await api.rooms()
            XCTFail("expected offline")
        } catch {
            XCTAssertEqual(error as? APIError, .offline)
        }
    }
}

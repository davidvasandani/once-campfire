import XCTest
@testable import Campfire

@MainActor
final class CableClientTests: XCTestCase {
    private var sockets: StubSockets!
    private var received: [CableEvent] = []
    private var task: Task<Void, Never>?

    override func setUp() async throws {
        try await super.setUp()
        sockets = StubSockets()
        received = []
    }

    override func tearDown() async throws {
        task?.cancel()
        try await super.tearDown()
    }

    private func start(_ client: CableClient) {
        let stream = client.events(roomID: 1)
        task = Task { @MainActor in
            for await event in stream {
                self.received.append(event)
            }
        }
    }

    private func connection(_ index: Int) async -> StubSockets.Connection {
        await eventually("connection \(index)") { sockets.connections.count > index }
        return sockets.connections[index]
    }

    func testHandshakeCarriesCredentialsAndOrigin() async throws {
        let credential = Credential(sessionToken: "abc", accessToken: Fixture.accessToken)
        start(Cable.client(StubHTTP(), sockets, credential: credential))
        _ = await connection(0)

        let request = try XCTUnwrap(sockets.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "wss://chat.example.com/cable")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer abc")
        XCTAssertEqual(request.value(forHTTPHeaderField: "cf-access-token"), Fixture.accessToken)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "CF_Authorization=\(Fixture.accessToken)")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "https://chat.example.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Sec-WebSocket-Protocol"), "actioncable-v1-json")
    }

    func testSubscribesAfterWelcomeAndDeliversRoomEvents() async {
        start(Cable.client(StubHTTP(), sockets))
        let connection = await connection(0)

        connection.push(Cable.welcome)
        await eventually("subscribe commands") { connection.sent.count == 2 }
        XCTAssertEqual(connection.sent, [
            CableClient.command("subscribe", Cable.room), CableClient.command("subscribe", Cable.presence),
        ])
        XCTAssertEqual(received, [])

        connection.push(Cable.confirm)
        connection.push(["type": "ping", "message": 1])
        connection.push(Cable.event("created", Fixture.message(5)))
        connection.push(Cable.event("updated", Fixture.message(5, body: "edited")))
        connection.push(Cable.event("removed", ["id": 5, "room_id": 1]))
        // Not this room's subscription, and not something understood.
        connection.push(["identifier": Cable.presence, "message": ["event": "created", "message": Fixture.message(6)]])
        connection.push(Cable.event("exploded", Fixture.message(7)))
        connection.push("not json")
        connection.push(Cable.event("created", Fixture.message(8)))

        await eventually("events") { received.count == 5 }
        XCTAssertEqual(received, [
            .subscribed,
            .room(.created(Fixture.decoded(Fixture.message(5)))),
            .room(.updated(Fixture.decoded(Fixture.message(5, body: "edited")))),
            .room(.removed(messageID: 5)),
            .room(.created(Fixture.decoded(Fixture.message(8)))),
        ])
    }

    func testRejectionEndsTheStreamWithoutReconnecting() async {
        start(Cable.client(StubHTTP(), sockets))
        let connection = await connection(0)

        connection.push(Cable.welcome)
        connection.push(Cable.reject)

        await eventually("rejected") { received == [.rejected] }
        await task?.value
        XCTAssertTrue(connection.isClosed)
        XCTAssertEqual(sockets.connections.count, 1)
    }

    func testReconnectsAndSubscribesAgainAfterTheServerDisconnects() async {
        start(Cable.client(StubHTTP(), sockets))
        let first = await connection(0)
        first.push(Cable.welcome)
        first.push(Cable.confirm)
        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])

        let second = await connection(1)
        XCTAssertTrue(first.isClosed)
        second.push(Cable.welcome)
        second.push(Cable.confirm)

        await eventually("second subscription") { received == [.subscribed, .disconnected(established: true), .subscribed] }
        XCTAssertEqual(second.sent.first, CableClient.command("subscribe", Cable.room))
    }

    func testAConnectionThatNeverAnswersIsReportedAsNotEstablished() async {
        start(Cable.client(StubHTTP(), sockets))
        let first = await connection(0)

        first.close()

        await eventually("disconnected") { received.first == .disconnected(established: false) }
        _ = await connection(1)
    }

    func testSilenceLongerThanTheLimitDropsTheConnection() async {
        var client = Cable.client(StubHTTP(), sockets)
        client.staleAfter = .milliseconds(60)
        start(client)
        let first = await connection(0)
        first.push(Cable.welcome)
        first.push(Cable.confirm)

        await eventually("stale connection closed") { first.isClosed }
        await eventually("reported") { received.contains(.disconnected(established: true)) }
    }

    func testRefreshesPresenceWhileConnected() async {
        var client = Cable.client(StubHTTP(), sockets)
        client.presenceRefresh = .milliseconds(20)
        start(client)
        let connection = await connection(0)
        connection.push(Cable.welcome)

        let refresh = CableClient.command("message", Cable.presence, data: #"{"action":"refresh"}"#)
        await eventually("presence refresh") { connection.sent.contains(refresh) }
    }

    func testCancellingClosesTheConnection() async {
        start(Cable.client(StubHTTP(), sockets))
        let connection = await connection(0)
        connection.push(Cable.welcome)
        connection.push(Cable.confirm)
        await eventually("subscribed") { received == [.subscribed] }

        task?.cancel()

        await eventually("closed") { connection.isClosed }
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(sockets.connections.count, 1)
    }
}

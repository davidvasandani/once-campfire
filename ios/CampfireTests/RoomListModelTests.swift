import XCTest
@testable import Campfire

@MainActor
final class RoomListModelTests: XCTestCase {
    private var http: StubHTTP!
    private var expired = 0
    private var model: RoomListModel!

    private let rooms: [[String: Any]] = [
        ["id": 1, "name": "All Talk", "kind": "open", "unread": true, "updated_at": Fixture.time(1)],
        ["id": 2, "name": "Designers", "kind": "closed", "unread": false, "updated_at": Fixture.time(2)],
        ["id": 3, "name": "Jason", "kind": "direct", "unread": false, "updated_at": Fixture.time(3)],
    ]

    override func setUp() async throws {
        try await super.setUp()
        http = StubHTTP { [rooms] _ in .json(["rooms": rooms]) }
        expired = 0
        model = RoomListModel(api: CampfireAPI(origin: Fixture.origin, transport: http, credential: Fixture.credential)) { [unowned self] in
            self.expired += 1
        }
    }

    func testLoadsAndGroupsRooms() async {
        XCTAssertEqual(model.phase, .loading)

        await model.load()

        XCTAssertEqual(model.phase, .loaded)
        XCTAssertEqual(model.sharedRooms.map(\.name), ["All Talk", "Designers"])
        XCTAssertEqual(model.directRooms.map(\.name), ["Jason"])
    }

    func testFirstLoadFailureShowsFailed() async {
        http.handle { _ in throw URLError(.notConnectedToInternet) }

        await model.load()

        XCTAssertEqual(model.phase, .failed)
        XCTAssertEqual(expired, 0)
    }

    func testRefreshFailureKeepsTheListAndMarksItStale() async {
        await model.load()
        http.handle { _ in throw URLError(.notConnectedToInternet) }

        await model.load()

        XCTAssertEqual(model.phase, .loaded)
        XCTAssertEqual(model.rooms.count, 3)
        XCTAssertTrue(model.isStale)
    }

    func testExpiredSessionIsReported() async {
        http.handle { _ in .error("unauthorized", status: 401) }

        await model.load()

        XCTAssertEqual(expired, 1)
    }

    func testMarkReadAndRemove() async {
        await model.load()

        model.markRead(1)
        model.remove(2)

        XCTAssertEqual(model.rooms.map(\.id), [1, 3])
        XCTAssertFalse(model.rooms[0].unread)
    }

    func testAnAnswerFromBeforeARoomWasRemovedDoesNotBringItBack() async {
        let gated = GatedHTTP(first: .json(["rooms": rooms]), then: .json(["rooms": rooms.filter { $0["id"] as? Int != 2 }]))
        model = RoomListModel(api: CampfireAPI(origin: Fixture.origin, transport: gated, credential: Fixture.credential)) {}
        let loading = Task { await model.load() }
        await eventually("request in flight") { gated.isWaiting }

        // Access to room 2 is lost while the answer is on its way.
        model.remove(2)
        gated.open()
        await loading.value

        XCTAssertEqual(model.rooms.map(\.id), [1, 3])
        XCTAssertEqual(gated.calls, 2)
    }

    func testAReloadDropsARoomTheServerNoLongerLists() async {
        await model.load()
        http.handle { [rooms] _ in .json(["rooms": Array(rooms.dropFirst())]) }

        await model.load()

        XCTAssertEqual(model.rooms.map(\.id), [2, 3])
    }
}

/// Holds its first answer back until `open()`, then gives a second answer
/// to every later request.
final class GatedHTTP: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let first: StubHTTP.Reply
    private let then: StubHTTP.Reply
    private var count = 0
    private var gate: CheckedContinuation<Void, Never>?

    init(first: StubHTTP.Reply, then: StubHTTP.Reply) {
        self.first = first
        self.then = then
    }

    var calls: Int { lock.withLock { count } }
    var isWaiting: Bool { lock.withLock { gate != nil } }

    func open() {
        let gate = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { self.gate = nil }
            return self.gate
        }
        gate?.resume()
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let number = lock.withLock { () -> Int in
            count += 1
            return count
        }
        if number == 1 {
            await withCheckedContinuation { continuation in
                lock.withLock { gate = continuation }
            }
        }
        let reply = number == 1 ? first : then
        return (reply.body, HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: nil)!)
    }
}

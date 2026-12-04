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

    func testAReloadDropsARoomTheServerNoLongerLists() async {
        await model.load()
        http.handle { [rooms] _ in .json(["rooms": Array(rooms.dropFirst())]) }

        await model.load()

        XCTAssertEqual(model.rooms.map(\.id), [2, 3])
    }
}

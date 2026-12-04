import XCTest
@testable import Campfire

@MainActor
final class ConversationModelTests: XCTestCase {
    private var server: FakeServer!
    private var http: StubHTTP!
    private var sockets: StubSockets!
    private var model: ConversationModel!
    private var expired = 0
    private var lostRooms: [Int] = []
    private var running: Task<Void, Never>?

    override func setUp() async throws {
        try await super.setUp()
        server = FakeServer()
        http = StubHTTP { [server] request in try server!.reply(to: request) }
        sockets = StubSockets()
        expired = 0
        lostRooms = []
        defer { model.retryDelay = .seconds(60) }
        model = ConversationModel(
            room: Fixture.room,
            api: CampfireAPI(origin: Fixture.origin, transport: http, credential: Fixture.credential),
            cable: Cable.client(http, sockets),
            onSessionExpired: { [unowned self] in self.expired += 1 },
            onAccessLost: { [unowned self] in self.lostRooms.append($0) }
        )
    }

    override func tearDown() async throws {
        running?.cancel()
        try await super.tearDown()
    }

    /// Starts the model and brings its live connection up.
    @discardableResult
    private func goLive() async -> StubSockets.Connection {
        running = Task { await model.run() }
        return await subscribe(0)
    }

    private func subscribe(_ index: Int) async -> StubSockets.Connection {
        await eventually("connection \(index)") { sockets.connections.count > index }
        let connection = sockets.connections[index]
        connection.push(Cable.welcome)
        connection.push(Cable.confirm)
        await eventually("live") { model.connection == .live }
        return connection
    }

    private var ids: [Int] { model.messages.map(\.id) }
    private var messageRoutes: [String] { http.requests.map(\.route).filter { $0.contains("/messages") } }

    // MARK: History

    func testLoadsTheLatestPageInOrder() async {
        server.seed(1...3)

        await model.loadLatest()

        XCTAssertEqual(model.phase, .loaded)
        XCTAssertEqual(ids, [1, 2, 3])
        XCTAssertFalse(model.hasOlder)
    }

    func testLoadsOlderPagesOnDemand() async {
        server.seed(1...50)
        await model.loadLatest()
        XCTAssertEqual(ids, Array(11...50))
        XCTAssertTrue(model.hasOlder)

        await model.loadOlder()

        XCTAssertEqual(ids, Array(1...50))
        XCTAssertFalse(model.hasOlder)
        XCTAssertEqual(messageRoutes.last, "GET /native/rooms/1/messages?before=11")
    }

    func testLoadingOlderRecoversWhenTheOldestMessageWasDeleted() async {
        server.seed(1...50)
        await model.loadLatest()
        server.remove(11)

        await model.loadOlder()

        // The latest 40 of what remains: the deleted message is gone.
        XCTAssertEqual(ids, [10] + Array(12...50))
        XCTAssertTrue(model.hasOlder)
        await model.loadOlder()
        XCTAssertEqual(ids, Array(1...10) + Array(12...50))
    }

    func testTextLongerThanTheServerTakesIsNotSent() async {
        await model.loadLatest()
        let long = String(repeating: "x", count: ConversationModel.maxBodyLength + 1)

        XCTAssertTrue(model.isTooLong(long))
        XCTAssertFalse(model.canSend(long))
        XCTAssertTrue(model.canSend(String(long.dropLast())))
        let sent = await model.send(long)

        XCTAssertFalse(sent)
        XCTAssertEqual(model.pending, [])
        XCTAssertEqual(server.messages.count, 0)
    }

    func testMessagesArrivingBeforeTheFirstCatchUpSucceedsDoNotHideAGap() async {
        server.seed(1...3)
        running = Task { await model.run() }
        await eventually("history") { ids == [1, 2, 3] }
        // Posted between the history request and the subscription.
        server.seed(4...5)
        server.failAfterPages = true
        let connection = await subscribe(0)
        await eventually("first catch-up tried") { messageRoutes.contains("GET /native/rooms/1/messages?after=3") }

        server.failAfterPages = false
        connection.push(Cable.event("created", server.post(6)))

        await eventually("gap filled") { ids == Array(1...6) }
    }

    func testLoadingOlderWorksAfterEverythingLoadedWasDeleted() async {
        server.seed(1...50)
        let connection = await goLive()
        for id in 11...50 {
            server.remove(id)
            connection.push(Cable.event("removed", ["id": id, "room_id": 1]))
        }
        await eventually("all removed") { ids.isEmpty }
        XCTAssertTrue(model.hasOlder)

        await model.loadOlder()

        XCTAssertEqual(ids, Array(1...10))
    }

    func testFirstLoadFailureCanBeRetried() async {
        server.seed(1...2)
        server.override = StubHTTP.Reply(status: 502)
        await model.loadLatest()
        XCTAssertEqual(model.phase, .failed)

        server.override = nil
        await model.loadLatest()

        XCTAssertEqual(model.phase, .loaded)
        XCTAssertEqual(ids, [1, 2])
    }

    // MARK: Sending

    func testSendShowsThePendingTextThenTheMessageOnce() async {
        await goLive()

        let sent = await model.send("  hello there \n")

        XCTAssertTrue(sent)
        XCTAssertEqual(model.pending, [])
        XCTAssertEqual(model.messages.map(\.body.plainText), ["hello there"])
        XCTAssertEqual(server.messages.count, 1)
    }

    func testBlankTextIsNotSent() async {
        await model.loadLatest()

        let sent = await model.send(" \n ")

        XCTAssertFalse(sent)
        XCTAssertEqual(model.pending, [])
        XCTAssertEqual(server.messages.count, 0)
    }

    func testOwnMessageArrivingLiveAndAsTheAnswerShowsOnce() async {
        let connection = await goLive()
        await model.send("only once")
        let stored = server.messages[0]

        // The broadcast of the same message, as the room channel sends it.
        connection.push(Cable.event("created", stored))
        connection.push(Cable.event("created", Fixture.message(2000)))

        await eventually("later event") { ids.contains(2000) }
        XCTAssertEqual(model.messages.filter { $0.body.plainText == "only once" }.count, 1)
        XCTAssertEqual(model.pending, [])
    }

    func testLiveCopyArrivingBeforeTheAnswerClearsThePendingText() async {
        let connection = await goLive()
        server.failSends = true
        await model.send("raced")
        let clientID = model.pending[0].id

        connection.push(Cable.event("created", Fixture.message(1500, body: "raced", clientID: clientID)))

        await eventually("pending cleared") { model.pending.isEmpty }
        XCTAssertEqual(model.messages.map(\.body.plainText), ["raced"])
    }

    func testFailedSendCanBeRetriedWithoutPostingTwice() async {
        await goLive()
        server.failSends = true
        await model.send("try me")
        XCTAssertEqual(model.pending.map(\.failed), [true])
        let clientID = model.pending[0].id

        // The server did receive it; only the answer was lost.
        server.post(1200, body: "try me", clientID: clientID)
        server.failSends = false
        await model.retry(clientID)

        XCTAssertEqual(model.pending, [])
        XCTAssertEqual(model.messages.map(\.id), [1200])
        XCTAssertEqual(server.messages.count, 1)
        let bodies = http.requests.filter { $0.httpMethod == "POST" }.compactMap { ($0.jsonBody["message"] as? [String: String])?["client_message_id"] }
        XCTAssertEqual(bodies, [clientID, clientID])
    }

    func testFailedSendCanBeDiscarded() async {
        await goLive()
        server.failSends = true
        await model.send("never mind")

        model.discard(model.pending[0].id)

        XCTAssertEqual(model.pending, [])
    }

    // MARK: Live

    func testLiveCreateUpdateAndRemove() async {
        server.seed(1...2)
        let connection = await goLive()

        connection.push(Cable.event("created", Fixture.message(3, creator: "Jason")))
        await eventually("created") { ids == [1, 2, 3] }

        connection.push(Cable.event("updated", Fixture.message(2, body: "edited")))
        await eventually("updated") { model.messages[1].body.plainText == "edited" }

        connection.push(Cable.event("removed", ["id": 1, "room_id": 1]))
        await eventually("removed") { ids == [2, 3] }
    }

    func testReconnectingCatchesUpWithoutDuplicates() async {
        server.seed(1...3)
        let first = await goLive()
        XCTAssertEqual(ids, [1, 2, 3])

        // 45 messages are posted while the connection is down: two pages.
        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])
        await eventually("reconnecting") { model.connection == .reconnecting }
        server.seed(4...48)

        let second = await subscribe(1)
        await eventually("caught up") { ids.count == 48 }
        // One of them also arrives live, late.
        second.push(Cable.event("created", server.messages[10]))
        second.push(Cable.event("created", Fixture.message(49)))
        await eventually("live again") { ids.last == 49 }

        XCTAssertEqual(ids, Array(1...49))
        XCTAssertTrue(messageRoutes.contains("GET /native/rooms/1/messages?after=3"))
        XCTAssertTrue(messageRoutes.contains("GET /native/rooms/1/messages?after=43"))
    }

    /// HTTP can work while the live connection is down. A send made then
    /// must not move the point catch-up resumes from past what was missed.
    func testASendWhileDisconnectedDoesNotHideWhatWasMissed() async {
        server.seed(1...3)
        let first = await goLive()

        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])
        await eventually("reconnecting") { model.connection == .reconnecting }
        server.seed(4...6)
        await model.send("sent while disconnected")
        XCTAssertEqual(model.messages.last?.body.plainText, "sent while disconnected")

        _ = await subscribe(1)

        await eventually("missed messages") { ids.count == 7 }
        XCTAssertEqual(Array(ids.prefix(6)), Array(1...6))
        XCTAssertTrue(messageRoutes.contains("GET /native/rooms/1/messages?after=3"))
    }

    func testAFailedCatchUpIsRetriedBeforeLiveEventsMoveOn() async {
        server.seed(1...3)
        let first = await goLive()

        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])
        await eventually("reconnecting") { model.connection == .reconnecting }
        server.seed(4...6)
        server.failAfterPages = true
        let second = await subscribe(1)
        let catchUps = { self.messageRoutes.filter { $0 == "GET /native/rooms/1/messages?after=3" }.count }
        // One when the room first went live, and now the one that fails.
        await eventually("catch-up tried") { catchUps() == 2 }
        XCTAssertEqual(ids, [1, 2, 3])

        // The next live message doesn't hide the gap behind it.
        server.failAfterPages = false
        second.push(Cable.event("created", server.post(7)))

        await eventually("gap filled") { ids == Array(1...7) }
        XCTAssertEqual(catchUps(), 3)
    }

    func testAFailedCatchUpIsRetriedAfterAPauseWithoutAnotherMessage() async {
        server.seed(1...3)
        model.retryDelay = .milliseconds(20)
        let first = await goLive()

        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])
        await eventually("reconnecting") { model.connection == .reconnecting }
        server.seed(4...6)
        server.failAfterPages = true
        _ = await subscribe(1)
        await eventually("failed attempts") { messageRoutes.filter { $0.hasSuffix("after=3") }.count >= 3 }
        XCTAssertEqual(ids, [1, 2, 3])

        server.failAfterPages = false

        await eventually("gap filled") { ids == Array(1...6) }
        let settled = messageRoutes.count
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(messageRoutes.count, settled, "no more retries once caught up")
    }

    /// Broadcasts can arrive out of order: a later message's can overtake
    /// an earlier one's. Only fetched pages say where catch-up resumes.
    func testLiveEventsDoNotMoveTheCatchUpPoint() async {
        server.seed(1...3)
        let first = await goLive()
        server.seed(4...5)
        first.push(Cable.event("created", server.messages[4]))
        await eventually("later message") { ids == [1, 2, 3, 5] }

        // The connection drops before message 4's broadcast.
        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])
        await eventually("reconnecting") { model.connection == .reconnecting }
        _ = await subscribe(1)

        await eventually("earlier message") { ids == [1, 2, 3, 4, 5] }
    }

    func testAnEditToAMessageNotLoadedDoesNotMoveOlderPaging() async {
        server.seed(1...50)
        let connection = await goLive()
        XCTAssertEqual(ids.first, 11)

        connection.push(Cable.event("updated", Fixture.message(2, body: "edited long ago", editedAfter: 100)))
        connection.push(Cable.event("created", server.post(51)))
        await eventually("later event") { ids.last == 51 }
        XCTAssertEqual(ids.first, 11)

        await model.loadOlder()
        XCTAssertEqual(ids, Array(1...51))
        XCTAssertEqual(messageRoutes.last, "GET /native/rooms/1/messages?before=11")
    }

    func testAnEditThatArrivesBeforeItsPageIsKept() async {
        server.seed(1...50)
        let connection = await goLive()

        // Message 2 is edited while it is still on an unloaded page.
        connection.push(Cable.event("updated", Fixture.message(2, body: "edited before loading", editedAfter: 100)))
        connection.push(Cable.event("created", server.post(51)))
        await eventually("later event") { ids.last == 51 }

        // The page, fetched from a server copy older than the edit.
        await model.loadOlder()

        XCTAssertEqual(model.messages.first { $0.id == 2 }?.body.plainText, "edited before loading")
        XCTAssertEqual(ids, Array(1...51))
    }

    func testAMessageArrivingWhileTheRoomReloadsIsKept() async {
        server.seed(1...50)
        let connection = await goLive()
        server.remove(11)
        // The reload's snapshot is taken, and then a message arrives live
        // before the answer reaches the app.
        http.handle { [server] request in
            let reply = try server!.reply(to: request)
            if request.route == "GET /native/rooms/1/messages" {
                connection.push(Cable.event("created", Fixture.message(51)))
                connection.push(Cable.event("updated", Fixture.message(50, body: "edited during the reload", editedAfter: 100)))
                Thread.sleep(forTimeInterval: 0.05)
            }
            return reply
        }

        await model.loadOlder()
        await eventually("live message kept") { ids.last == 51 }
        try? await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(ids.last, 51)
        XCTAssertFalse(ids.contains(11))
        XCTAssertEqual(model.messages.first { $0.id == 50 }?.body.plainText, "edited during the reload")
    }

    func testALateAnswerDoesNotUndoALiveEdit() async {
        let connection = await goLive()
        // The edit is broadcast while the send's answer is still on its way.
        server.duringSend = { message in
            var edited = message
            edited["body"] = ["plain_text": "edited meanwhile"]
            edited["updated_at"] = Fixture.time(3000)
            connection.push(Cable.event("updated", edited))
        }
        let before = http.requests.count

        let sending = Task { _ = await model.send("original") }
        await eventually("send started") { http.requests.count > before }
        await sending.value
        await eventually("settled") { model.messages.count == 1 && model.pending.isEmpty }
        try? await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(model.messages.map(\.body.plainText), ["edited meanwhile"])
    }

    func testALateAnswerDoesNotBringBackADeletedMessage() async {
        let connection = await goLive()
        server.duringSend = { message in
            connection.push(Cable.event("removed", ["id": message["id"] as! Int, "room_id": 1]))
        }

        await model.send("deleted at once")
        connection.push(Cable.event("created", Fixture.message(2000)))
        await eventually("later event") { ids.contains(2000) }

        XCTAssertEqual(ids, [2000])
    }

    func testCatchUpClearsTheScreenWhenEverythingWasDeleted() async {
        server.seed(1...1)
        let first = await goLive()

        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])
        await eventually("reconnecting") { model.connection == .reconnecting }
        server.remove(1)
        _ = await subscribe(1)

        await eventually("cleared") { ids.isEmpty }
        XCTAssertEqual(model.phase, .loaded)
    }

    /// With the last fetched message deleted and more than a page posted
    /// since, starting over would show only the newest page and lose the
    /// rest. Catch-up pages from the message before it instead.
    func testCatchUpSurvivesItsAnchorBeingDeletedAcrossManyPages() async {
        server.seed(1...3)
        let first = await goLive()

        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])
        await eventually("reconnecting") { model.connection == .reconnecting }
        server.remove(3)
        server.seed(4...60)
        _ = await subscribe(1)

        await eventually("everything fetched") { ids == [1, 2] + Array(4...60) }
        XCTAssertTrue(messageRoutes.contains("GET /native/rooms/1/messages?after=2"))
    }

    func testChangesMadeWhileAwayAreCorrectedOnReconnecting() async {
        server.seed(1...5)
        let first = await goLive()

        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])
        await eventually("reconnecting") { model.connection == .reconnecting }
        server.remove(2)
        server.remove(4)
        server.post(4, body: "edited while away")
        _ = await subscribe(1)

        await eventually("corrected") { ids == [1, 3, 4, 5] && model.messages[2].body.plainText == "edited while away" }
    }

    func testADeletionAtTheStartOfAShortRoomIsCorrectedOnReconnecting() async {
        server.seed(1...3)
        let first = await goLive()

        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])
        await eventually("reconnecting") { model.connection == .reconnecting }
        server.remove(1)
        _ = await subscribe(1)

        await eventually("corrected") { ids == [2, 3] }
    }

    func testOlderPagesAreKeptWhenTheLatestPageIsRefreshed() async {
        server.seed(1...50)
        let first = await goLive()
        await model.loadOlder()
        XCTAssertEqual(ids, Array(1...50))

        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])
        await eventually("reconnecting") { model.connection == .reconnecting }
        server.remove(30)
        _ = await subscribe(1)

        await eventually("corrected") { !ids.contains(30) }
        XCTAssertEqual(ids, Array(1...29) + Array(31...50))
    }

    func testAMessageThatArrivedLiveAndWasDeletedWhileAwayIsRemoved() async {
        server.seed(1...3)
        let first = await goLive()
        first.push(Cable.event("created", server.post(4)))
        await eventually("live message") { ids == [1, 2, 3, 4] }

        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])
        await eventually("reconnecting") { model.connection == .reconnecting }
        server.remove(4)
        _ = await subscribe(1)

        await eventually("corrected") { ids == [1, 2, 3] }
    }

    func testAnEmptiedRoomIsShownEmptyOnReconnecting() async {
        server.seed(1...2)
        let first = await goLive()

        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])
        await eventually("reconnecting") { model.connection == .reconnecting }
        server.remove(1)
        server.remove(2)
        _ = await subscribe(1)

        await eventually("emptied") { ids.isEmpty }
    }

    /// Returning from the background runs the room again. What is held is
    /// kept, so more than a page posted meanwhile is all fetched.
    func testRunningAgainKeepsHistoryAndCatchesUpAcrossPages() async {
        server.seed(1...3)
        await goLive()
        running?.cancel()
        await running?.value
        server.seed(4...60)

        running = Task { await model.run() }
        _ = await subscribe(1)

        await eventually("everything fetched") { ids == Array(1...60) }
        XCTAssertTrue(messageRoutes.contains("GET /native/rooms/1/messages?after=3"))
    }

    func testASendAnsweredWhileTheRoomReloadsIsKept() async {
        server.seed(1...50)
        await goLive()
        server.remove(11)
        // The reload's snapshot is taken, and a send completes before the
        // snapshot reaches the app.
        let sending = Task { await model.loadOlder() }
        http.handle { [server, unowned self] request in
            if request.route == "GET /native/rooms/1/messages" {
                let snapshot = try server!.reply(to: request)
                let post = Task { @MainActor in _ = await self.model.send("sent during the reload") }
                _ = post
                Thread.sleep(forTimeInterval: 0.08)
                return snapshot
            }
            return try server!.reply(to: request)
        }
        await sending.value

        await eventually("send kept") { model.messages.contains { $0.body.plainText == "sent during the reload" } && model.pending.isEmpty }
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(model.messages.filter { $0.body.plainText == "sent during the reload" }.count, 1)
    }

    func testAChangeMadeBetweenLoadingAndSubscribingIsCorrected() async {
        server.seed(1...3)
        running = Task { await model.run() }
        await eventually("history") { ids == [1, 2, 3] }
        server.remove(2)

        _ = await subscribe(0)

        await eventually("corrected") { ids == [1, 3] }
    }

    func testCatchUpDoesNotResumeFromASendNewerThanItsDeletedAnchor() async {
        server.seed(1...1)
        let first = await goLive()

        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])
        await eventually("reconnecting") { model.connection == .reconnecting }
        server.remove(1)
        server.seed(2...4)
        await model.send("sent while disconnected")
        _ = await subscribe(1)

        await eventually("missed messages") { ids.count == 4 }
        XCTAssertEqual(Array(ids.prefix(3)), [2, 3, 4])
    }

    func testCatchUpStartsOverWhenTheNewestMessageWasDeleted() async {
        server.seed(1...3)
        let first = await goLive()

        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])
        await eventually("reconnecting") { model.connection == .reconnecting }
        server.remove(3)
        server.seed(4...5)
        _ = await subscribe(1)

        await eventually("reloaded") { ids == [1, 2, 4, 5] }
    }

    // MARK: Losing access

    func testRemovedMemberLosesHistoryWhenTheServerSaysSo() async {
        server.seed(1...3)
        await goLive()
        await model.send("draft in flight")
        XCTAssertFalse(model.messages.isEmpty)

        server.override = .error("room_not_found", status: 404)
        await model.loadOlder()
        await model.send("after removal")

        XCTAssertTrue(model.accessLost)
        XCTAssertEqual(model.messages, [])
        XCTAssertEqual(model.pending, [])
        XCTAssertEqual(lostRooms, [1])
        XCTAssertEqual(expired, 0)
    }

    func testRejectedSubscriptionEndsTheConversation() async {
        server.seed(1...3)
        let first = await goLive()

        // Revoking a membership closes the member's connections; the next
        // subscription is the one refused.
        first.push(["type": "disconnect", "reason": "remote", "reconnect": true])
        await eventually("second connection") { sockets.connections.count == 2 }
        sockets.connections[1].push(Cable.welcome)
        sockets.connections[1].push(Cable.reject)

        await eventually("access lost") { model.accessLost }
        await running?.value
        XCTAssertEqual(model.messages, [])
        XCTAssertEqual(lostRooms, [1])
        XCTAssertTrue(sockets.connections[1].isClosed)

        // Nothing that arrives afterwards is shown.
        sockets.connections[1].push(Cable.event("created", Fixture.message(9)))
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(model.messages, [])
        XCTAssertEqual(sockets.connections.count, 2)
    }

    // MARK: Session

    func testExpiredSessionIsReported() async {
        server.override = .error("unauthorized", status: 401)

        await model.loadLatest()

        XCTAssertEqual(expired, 1)
        XCTAssertFalse(model.accessLost)
    }

    func testAConnectionThatIsNeverAnsweredChecksTheSession() async {
        server.seed(1...2)
        running = Task { await model.run() }
        await eventually("first connection") { sockets.connections.count == 1 }
        server.override = .error("unauthorized", status: 401)

        // Cloudflare Access, or the server, turned the handshake away.
        sockets.connections[0].close()

        await eventually("session checked") { expired >= 1 }
        XCTAssertTrue(http.requests.map(\.route).contains("GET /native/session"))
    }

    func testAnEstablishedConnectionDroppingDoesNotCheckTheSession() async {
        let first = await goLive()

        first.push(["type": "disconnect", "reason": "server_restart", "reconnect": true])

        await eventually("reconnecting") { model.connection == .reconnecting }
        XCTAssertFalse(http.requests.map(\.route).contains("GET /native/session"))
        XCTAssertEqual(expired, 0)
    }
}

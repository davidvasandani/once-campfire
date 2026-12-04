import Foundation

protocol WebSocketConnection: Sendable {
    func send(_ text: String) async throws
    /// The next text frame. Throws once the connection is closed.
    func receive() async throws -> String
    func close()
}

protocol WebSocketTransport: Sendable {
    func connect(_ request: URLRequest) -> any WebSocketConnection
}

struct URLSessionWebSocketTransport: WebSocketTransport {
    /// The handshake is an HTTP request and carries the same credentials,
    /// so it gets the same refusal to follow a redirect.
    private let session = URLSession(configuration: URLSessionTransport.configuration(), delegate: NoRedirects(), delegateQueue: nil)

    func connect(_ request: URLRequest) -> any WebSocketConnection {
        let task = session.webSocketTask(with: request)
        task.resume()
        return Connection(task: task)
    }

    private struct Connection: WebSocketConnection {
        let task: URLSessionWebSocketTask

        func send(_ text: String) async throws {
            try await task.send(.string(text))
        }

        func receive() async throws -> String {
            while true {
                if case .string(let text) = try await task.receive() { return text }
            }
        }

        func close() {
            task.cancel(with: .goingAway, reason: nil)
        }
    }
}

enum CableEvent: Equatable, Sendable {
    /// The room's subscription is confirmed. Sent again after every
    /// reconnection, which is when to fetch what was missed.
    case subscribed
    case room(RoomEvent)
    /// The server refused the room: the person is not a member.
    case rejected
    /// The connection ended or could not be made; another attempt follows.
    /// `established` is false when the server was never heard from.
    case disconnected(established: Bool)
}

/// A room's live events over Action Cable (`actioncable-v1-json`).
///
/// One connection per open room, carrying two subscriptions:
/// `NativeRoomChannel` for message events, and the existing `PresenceChannel`
/// so the server knows the room is being read (it clears the unread mark and
/// holds back notifications, as for a browser tab).
struct CableClient: Sendable {
    let api: CampfireAPI
    let transport: any WebSocketTransport
    /// The server pings every 3 s. Silence this long means the connection is dead.
    var staleAfter: Duration = .seconds(10)
    /// The web client's interval; the server forgets a presence after 60 s.
    var presenceRefresh: Duration = .seconds(50)
    var backoff: @Sendable (_ attempt: Int) -> Duration = { attempt in
        .seconds(min(30, 1 << min(attempt, 5)))
    }

    func events(roomID: Int) -> AsyncStream<CableEvent> {
        AsyncStream { continuation in
            let current = CurrentConnection()
            let task = Task {
                await run(roomID: roomID, continuation: continuation, current: current)
                continuation.finish()
            }
            // Waiting for a frame doesn't notice cancellation; closing does.
            continuation.onTermination = { _ in
                task.cancel()
                current.close()
            }
        }
    }

    private func run(roomID: Int, continuation: AsyncStream<CableEvent>.Continuation, current: CurrentConnection) async {
        let room = Self.identifier(channel: "NativeRoomChannel", roomID: roomID)
        let presence = Self.identifier(channel: "PresenceChannel", roomID: roomID)
        var attempt = 0

        while !Task.isCancelled {
            let connection = transport.connect(request())
            current.set(connection)
            if Task.isCancelled {
                connection.close()
                return
            }
            let activity = Activity()
            let watchdog = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: staleAfter / 2)
                    if await activity.idle(longerThan: staleAfter) { connection.close() }
                }
            }
            let refresher = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: presenceRefresh)
                    if Task.isCancelled { break }
                    try? await connection.send(Self.command("message", presence, data: #"{"action":"refresh"}"#))
                }
            }

            var established = false
            var rejected = false
            receiving: do {
                while !Task.isCancelled {
                    let frame = Frame(try await connection.receive())
                    await activity.touch()

                    switch frame.type {
                    case "welcome":
                        established = true
                        try await connection.send(Self.command("subscribe", room))
                        try await connection.send(Self.command("subscribe", presence))
                    case "confirm_subscription" where frame.identifier == room:
                        attempt = 0
                        continuation.yield(.subscribed)
                    case "reject_subscription" where frame.identifier == room:
                        rejected = true
                        break receiving
                    case "disconnect":
                        break receiving
                    case nil where frame.identifier == room:
                        if let data = frame.message, let event = ChatJSON.roomEvent(from: data) {
                            continuation.yield(.room(event))
                        }
                    default:
                        break
                    }
                }
            } catch {}

            watchdog.cancel()
            refresher.cancel()
            connection.close()

            if rejected {
                continuation.yield(.rejected)
                return
            }
            if Task.isCancelled { return }

            continuation.yield(.disconnected(established: established))
            try? await Task.sleep(for: backoff(attempt))
            attempt += 1
        }
    }

    private func request() -> URLRequest {
        var request = URLRequest(url: api.url("/cable", scheme: "wss"))
        request.httpShouldHandleCookies = false
        for (name, value) in api.headers() where name != "Accept" {
            request.setValue(value, forHTTPHeaderField: name)
        }
        // Action Cable admits only its own origin.
        request.setValue(api.origin.url.absoluteString.trimmingSuffix("/"), forHTTPHeaderField: "Origin")
        request.setValue("actioncable-v1-json", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        return request
    }

    static func identifier(channel: String, roomID: Int) -> String {
        #"{"channel":"\#(channel)","room_id":\#(roomID)}"#
    }

    static func command(_ command: String, _ identifier: String, data: String? = nil) -> String {
        var object = ["command": command, "identifier": identifier]
        if let data { object["data"] = data }
        let json = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: json, as: UTF8.self)
    }

    /// One Action Cable frame: `{"type": …}` for the protocol's own
    /// messages, or `{"identifier": …, "message": …}` for a broadcast.
    private struct Frame {
        var type: String?
        var identifier: String?
        var message: Data?

        init(_ text: String) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
            type = object["type"] as? String
            identifier = object["identifier"] as? String
            if let message = object["message"], JSONSerialization.isValidJSONObject(message) {
                self.message = try? JSONSerialization.data(withJSONObject: message)
            }
        }
    }

    private final class CurrentConnection: @unchecked Sendable {
        private let lock = NSLock()
        private var connection: (any WebSocketConnection)?

        func set(_ connection: any WebSocketConnection) {
            lock.withLock { self.connection = connection }
        }

        func close() {
            lock.withLock { connection }?.close()
        }
    }

    private actor Activity {
        private var last = ContinuousClock.now

        func touch() {
            last = .now
        }

        func idle(longerThan limit: Duration) -> Bool {
            ContinuousClock.now - last > limit
        }
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}

import CryptoKit
import Foundation
import XCTest
@testable import Campfire

enum Fixture {
    static let origin = try! ServerAddress.parse("https://chat.example.com").get()
    static let credential = Credential(sessionToken: "sessiontoken0123456789AB", accessToken: nil)
    static let accessToken = "aGVhZGVy.cGF5bG9hZA.c2lnbmF0dXJl-_"

    static func time(_ second: Int) -> String {
        String(format: "2026-12-04T10:%02d:%02d.000Z", second / 60, second % 60)
    }

    static func message(_ id: Int, body: String? = nil, clientID: String? = nil, room: Int = 1, creator: String = "Ann", editedAfter: Int = 0) -> [String: Any] {
        [
            "id": id, "client_message_id": clientID ?? "client-\(id)", "room_id": room,
            "body": ["plain_text": body ?? "message \(id)"], "attachment": NSNull(),
            "created_at": time(id), "updated_at": time(id + editedAfter),
            "creator": ["id": creator == "Ann" ? 2 : 3, "name": creator],
        ]
    }

    static func json(_ object: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    static func decoded(_ object: [String: Any]) -> Message {
        try! ChatJSON.decoder().decode(Message.self, from: json(object))
    }

    static let room = Room(id: 1, name: "All Talk", kind: "open", unread: true, updatedAt: Date(timeIntervalSince1970: 0))
}

/// Answers requests from a closure and remembers them.
final class StubHTTP: HTTPTransport, @unchecked Sendable {
    struct Reply {
        var status = 200
        var body = Data()
        var headers: [String: String] = [:]

        static func json(_ object: Any, status: Int = 200) -> Reply {
            Reply(status: status, body: Fixture.json(object))
        }

        static func error(_ code: String, status: Int) -> Reply {
            .json(["error": code], status: status)
        }
    }

    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private var handler: (URLRequest) throws -> Reply

    init(_ handler: @escaping (URLRequest) throws -> Reply = { _ in .error("unauthorized", status: 401) }) {
        self.handler = handler
    }

    var requests: [URLRequest] {
        lock.withLock { recorded }
    }

    func handle(_ handler: @escaping (URLRequest) throws -> Reply) {
        lock.withLock { self.handler = handler }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let reply = try lock.withLock {
            recorded.append(request)
            return try handler(request)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        return (reply.body, response)
    }
}

extension URLRequest {
    var route: String {
        "\(httpMethod ?? "GET") \(url?.path ?? "")" + (url?.query.map { "?\($0)" } ?? "")
    }

    var jsonBody: [String: Any] {
        (try? JSONSerialization.jsonObject(with: httpBody ?? Data()) as? [String: Any]) ?? [:]
    }
}

/// A small stand-in for the server's `/native` room endpoints.
final class FakeServer: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [[String: Any]] = []
    private var nextID = 1000
    var failSends = false
    /// Called while a send is being answered, before the answer goes out.
    var duringSend: (([String: Any]) -> Void)?
    var failAfterPages = false
    var override: StubHTTP.Reply?

    var messages: [[String: Any]] {
        lock.withLock { stored }
    }

    func seed(_ ids: ClosedRange<Int>) {
        lock.withLock { stored += ids.map { Fixture.message($0) } }
    }

    @discardableResult
    func post(_ id: Int, body: String? = nil, clientID: String? = nil) -> [String: Any] {
        let message = Fixture.message(id, body: body, clientID: clientID)
        lock.withLock { stored.append(message) }
        return message
    }

    func remove(_ id: Int) {
        lock.withLock { stored.removeAll { $0["id"] as? Int == id } }
    }

    func reply(to request: URLRequest) throws -> StubHTTP.Reply {
        try lock.withLock {
            if let override { return override }
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            switch (request.httpMethod, request.url!.path) {
            case ("GET", "/native/session"):
                return .json(["user": ["id": 2, "name": "Ann"], "account": ["name": "Example"]])
            case ("GET", "/native/rooms/1/messages"):
                let ids = stored.compactMap { $0["id"] as? Int }
                if let before = query.first(where: { $0.name == "before" })?.value.flatMap(Int.init) {
                    guard ids.contains(before) else { return .error("message_not_found", status: 404) }
                    return .json(["messages": Array(stored.filter { ($0["id"] as! Int) < before }.suffix(40))])
                }
                if let after = query.first(where: { $0.name == "after" })?.value.flatMap(Int.init) {
                    if failAfterPages { return StubHTTP.Reply(status: 502) }
                    guard ids.contains(after) else { return .error("message_not_found", status: 404) }
                    return .json(["messages": Array(stored.filter { ($0["id"] as! Int) > after }.prefix(40))])
                }
                return .json(["messages": Array(stored.suffix(40))])
            case ("POST", "/native/rooms/1/messages"):
                if failSends { throw URLError(.networkConnectionLost) }
                let sent = request.jsonBody["message"] as? [String: Any] ?? [:]
                let clientID = sent["client_message_id"] as? String ?? ""
                if let existing = stored.first(where: { $0["client_message_id"] as? String == clientID }) {
                    return .json(existing)
                }
                nextID += 1
                let message = Fixture.message(nextID, body: sent["body"] as? String, clientID: clientID)
                stored.append(message)
                duringSend?(message)
                return .json(message, status: 201)
            default:
                return .error("room_not_found", status: 404)
            }
        }
    }
}

/// Hands out connections the test feeds frames to.
final class StubSockets: WebSocketTransport, @unchecked Sendable {
    final class Connection: WebSocketConnection, @unchecked Sendable {
        private let lock = NSLock()
        private var queue: [String] = []
        private var waiter: CheckedContinuation<String, Error>?
        private var closed = false
        private var sentFrames: [String] = []

        var sent: [String] { lock.withLock { sentFrames } }
        var isClosed: Bool { lock.withLock { closed } }

        func push(_ frame: String) {
            lock.lock()
            if let waiter {
                self.waiter = nil
                lock.unlock()
                waiter.resume(returning: frame)
            } else {
                queue.append(frame)
                lock.unlock()
            }
        }

        func push(_ object: [String: Any]) {
            push(String(decoding: Fixture.json(object), as: UTF8.self))
        }

        func send(_ text: String) async throws {
            try lock.withLock {
                if closed { throw URLError(.networkConnectionLost) }
                sentFrames.append(text)
            }
        }

        func receive() async throws -> String {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if !queue.isEmpty {
                    let frame = queue.removeFirst()
                    lock.unlock()
                    continuation.resume(returning: frame)
                } else if closed {
                    lock.unlock()
                    continuation.resume(throwing: URLError(.networkConnectionLost))
                } else {
                    waiter = continuation
                    lock.unlock()
                }
            }
        }

        func close() {
            lock.lock()
            closed = true
            let waiter = self.waiter
            self.waiter = nil
            lock.unlock()
            waiter?.resume(throwing: URLError(.networkConnectionLost))
        }
    }

    private let lock = NSLock()
    private var made: [Connection] = []
    private var recorded: [URLRequest] = []

    var connections: [Connection] { lock.withLock { made } }
    var requests: [URLRequest] { lock.withLock { recorded } }

    func connect(_ request: URLRequest) -> any WebSocketConnection {
        lock.withLock {
            let connection = Connection()
            made.append(connection)
            recorded.append(request)
            return connection
        }
    }
}

final class MemoryCredentialStore: CredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Credential] = [:]
    var refusesSave = false

    func load(for origin: ServerOrigin) -> Credential? {
        lock.withLock { items[origin.url.absoluteString] }
    }

    @discardableResult
    func save(_ credential: Credential, for origin: ServerOrigin) -> Bool {
        lock.withLock {
            if refusesSave { return false }
            items[origin.url.absoluteString] = credential
            return true
        }
    }

    func delete(for origin: ServerOrigin) {
        lock.withLock { items[origin.url.absoluteString] = nil }
    }
}

@MainActor
final class StubAuthenticator: WebAuthenticating {
    private(set) var opened: [URL] = []
    var answer: (URL) throws -> URL = { _ in throw WebAuthenticationError.cancelled }

    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        opened.append(url)
        await Task.yield()
        return try answer(url)
    }
}

extension XCTestCase {
    /// Waits for something another task will make true.
    @MainActor
    func eventually(
        _ what: String = "condition", timeout: TimeInterval = 3,
        file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

enum Cable {
    static let room = CableClient.identifier(channel: "NativeRoomChannel", roomID: 1)
    static let presence = CableClient.identifier(channel: "PresenceChannel", roomID: 1)

    static var welcome: [String: Any] { ["type": "welcome"] }
    static var confirm: [String: Any] { ["type": "confirm_subscription", "identifier": room] }
    static var reject: [String: Any] { ["type": "reject_subscription", "identifier": room] }

    static func event(_ name: String, _ message: [String: Any]) -> [String: Any] {
        ["identifier": room, "message": ["event": name, "message": message]]
    }

    static func client(_ http: any HTTPTransport, _ sockets: StubSockets, credential: Credential = Fixture.credential) -> CableClient {
        var client = CableClient(
            api: CampfireAPI(origin: Fixture.origin, transport: http, credential: credential),
            transport: sockets
        )
        client.backoff = { _ in .milliseconds(1) }
        return client
    }
}

/// What the server does to an Access token (`Native::SealedBox`), for tests
/// that play the server.
enum TestSealer {
    static func seal(_ plaintext: String, to recipient: String, context: String) -> String {
        let recipientKey = try! Curve25519.KeyAgreement.PublicKey(rawRepresentation: PKCE.data(base64URL: recipient)!)
        let sender = Curve25519.KeyAgreement.PrivateKey()
        let key = try! sender.sharedSecretFromKeyAgreement(with: recipientKey).hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: sender.publicKey.rawRepresentation + recipientKey.rawRepresentation,
            sharedInfo: SealedBox.info, outputByteCount: 32
        )
        let sealed = try! AES.GCM.seal(Data(plaintext.utf8), using: key, authenticating: Data(context.utf8))
        return PKCE.base64URL(sender.publicKey.rawRepresentation + sealed.combined!)
    }
}

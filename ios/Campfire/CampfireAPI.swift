import Foundation

protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Refuses every redirect, for any task in the session. The app's
/// credentials go to the selected server and nowhere it points to.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

/// A session with no cookie jar, no cache and no credential storage, that
/// never follows a redirect.
struct URLSessionTransport: HTTPTransport {
    private let session = URLSession(configuration: Self.configuration(), delegate: NoRedirects(), delegateQueue: nil)

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        return configuration
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response)
    }
}

enum APIError: Error, Equatable, Sendable {
    /// The session is gone, or Cloudflare Access no longer lets the request
    /// through. Either way the person signs in again.
    case sessionExpired
    /// The code from the browser was refused.
    case signInRefused
    /// The person is not, or is no longer, a member of the room.
    case roomNotFound
    /// The message a page was asked from no longer exists.
    case messageNotFound
    case invalidMessage
    case rateLimited
    /// The server has no `/native` endpoints.
    case unsupportedServer
    case server
    case offline
}

/// The server's JSON API for one origin. A value with a credential makes
/// authorized requests; `exchange` and the probe need none.
struct CampfireAPI: Sendable {
    static let pageSize = 40

    let origin: ServerOrigin
    let transport: any HTTPTransport
    var credential: Credential?
    var userAgent = "Campfire iOS"

    func with(_ credential: Credential?) -> CampfireAPI {
        var copy = self
        copy.credential = credential
        return copy
    }

    // MARK: Session

    /// Trades the browser's code for a session. Runs with the Access token
    /// from the same handoff, because this request passes Access too.
    func exchange(grant: SignInGrant, verifier: String) async throws -> (Credential, Identity) {
        struct Response: Decodable {
            let token: String
            let user: ChatUser
            let account: Identity.Account
        }

        let api = with(Credential(sessionToken: "", accessToken: grant.accessToken))
        let response: Response = try await api.request(
            "POST", "/native/session", body: ["code": grant.code, "code_verifier": verifier], authorized: false,
            unauthorized: .signInRefused
        )
        guard !response.token.isEmpty else { throw APIError.server }
        return (
            Credential(sessionToken: response.token, accessToken: grant.accessToken),
            Identity(user: response.user, account: response.account)
        )
    }

    func identity() async throws -> Identity {
        try await request("GET", "/native/session")
    }

    /// Ends the session on the server. Succeeds when the server ended it,
    /// or answers with its own 401 `unauthorized`, which says it was already
    /// gone. Any other refusal proves neither, and throws.
    func signOut() async throws {
        do {
            _ = try await send("DELETE", "/native/session", body: nil, authorized: true, unauthorized: .sessionExpired)
        } catch let refusal as Refusal where refusal.status == 401 && refusal.code == "unauthorized" {
            return
        } catch let refusal as Refusal {
            throw refusal.error
        }
    }

    // MARK: Rooms and messages

    func rooms() async throws -> [Room] {
        struct Response: Decodable {
            let rooms: [Room]
        }
        let response: Response = try await request("GET", "/native/rooms")
        return response.rooms
    }

    enum Page: Equatable, Sendable {
        case latest
        case before(Int)
        case after(Int)
    }

    func messages(roomID: Int, page: Page = .latest) async throws -> [Message] {
        struct Response: Decodable {
            let messages: [Message]
        }
        var query: [URLQueryItem] = []
        switch page {
        case .latest: break
        case .before(let id): query = [URLQueryItem(name: "before", value: String(id))]
        case .after(let id): query = [URLQueryItem(name: "after", value: String(id))]
        }
        let response: Response = try await request("GET", "/native/rooms/\(roomID)/messages", query: query)
        return response.messages
    }

    func send(roomID: Int, body: String, clientMessageID: String) async throws -> Message {
        try await request(
            "POST", "/native/rooms/\(roomID)/messages",
            body: ["message": ["body": body, "client_message_id": clientMessageID]]
        )
    }

    // MARK: Requests

    /// Headers every request and the live connection carry.
    func headers(authorized: Bool = true) -> [String: String] {
        var headers = ["Accept": "application/json", "User-Agent": userAgent]
        if authorized, let token = credential?.sessionToken, !token.isEmpty {
            headers["Authorization"] = "Bearer \(token)"
        }
        if let accessToken = credential?.accessToken {
            headers["cf-access-token"] = accessToken
            headers["Cookie"] = "CF_Authorization=\(accessToken)"
        }
        return headers
    }

    func url(_ path: String, query: [URLQueryItem] = [], scheme: String? = nil) -> URL {
        var components = URLComponents(url: origin.url, resolvingAgainstBaseURL: false) ?? URLComponents()
        components.path = path
        components.queryItems = query.isEmpty ? nil : query
        if let scheme { components.scheme = scheme }
        return components.url ?? origin.url
    }

    private func request<Response: Decodable>(
        _ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil,
        authorized: Bool = true, unauthorized: APIError = .sessionExpired
    ) async throws -> Response {
        let data: Data
        do {
            data = try await send(method, path, query: query, body: body, authorized: authorized, unauthorized: unauthorized)
        } catch let refusal as Refusal {
            throw refusal.error
        }
        do {
            return try ChatJSON.decoder().decode(Response.self, from: data)
        } catch {
            throw APIError.server
        }
    }

    private func send(
        _ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]?,
        authorized: Bool, unauthorized: APIError
    ) async throws -> Data {
        var request = URLRequest(url: url(path, query: query))
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        for (name, value) in headers(authorized: authorized) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw APIError.offline
        }

        if (200..<300).contains(response.statusCode) { return data }
        throw Refusal(
            error: Self.error(status: response.statusCode, data: data, unauthorized: unauthorized),
            status: response.statusCode, code: Self.serverCode(data)
        )
    }

    /// An error answer, with the status and the server's own `error` code
    /// when it gave one. Something in front of the server gives none.
    private struct Refusal: Error {
        let error: APIError
        let status: Int
        let code: String?
    }

    private static func serverCode(_ data: Data) -> String? {
        struct Body: Decodable {
            let error: String
        }
        return (try? JSONDecoder().decode(Body.self, from: data))?.error
    }

    /// The server's own refusals are JSON with an `error` code. Anything
    /// else at these statuses came from in front of it: Cloudflare Access
    /// answers a request it won't admit with a redirect to its sign-in page
    /// or a bare 401 or 403.
    static func error(status: Int, data: Data, unauthorized: APIError) -> APIError {
        let code = serverCode(data)

        switch (status, code) {
        case (401, "invalid_grant"): return .signInRefused
        case (401, _), (403, nil), (300..<400, _): return unauthorized
        case (404, "room_not_found"): return .roomNotFound
        case (404, "message_not_found"): return .messageNotFound
        case (404, nil): return .unsupportedServer
        case (400, _), (422, _): return .invalidMessage
        case (429, _): return .rateLimited
        default: return .server
        }
    }
}

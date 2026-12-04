import Foundation

/// What the server's `/native` endpoints return (`contracts/native-api.md`).
struct ChatUser: Codable, Equatable, Sendable {
    let id: Int
    let name: String
}

struct Identity: Codable, Equatable, Sendable {
    struct Account: Codable, Equatable, Sendable {
        let name: String
    }

    let user: ChatUser
    let account: Account
}

struct Room: Codable, Equatable, Identifiable, Sendable {
    let id: Int
    let name: String
    /// `open`, `closed` or `direct`. Kept as text so a kind added later
    /// still decodes.
    let kind: String
    var unread: Bool
    let updatedAt: Date

    var isDirect: Bool { kind == "direct" }
}

struct Message: Codable, Equatable, Identifiable, Sendable {
    struct Body: Codable, Equatable, Sendable {
        let plainText: String
    }

    struct Attachment: Codable, Equatable, Sendable {
        let filename: String
    }

    let id: Int
    let clientMessageId: String
    let roomId: Int
    let body: Body
    let attachment: Attachment?
    let createdAt: Date
    let updatedAt: Date
    let creator: ChatUser
}

/// A change to a room's messages, from the live channel.
enum RoomEvent: Equatable, Sendable {
    case created(Message)
    case updated(Message)
    case removed(messageID: Int)
}

enum ChatJSON {
    /// The server writes times as ISO 8601 with milliseconds, in UTC.
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) {
                return date
            }
            if let date = try? Date.ISO8601FormatStyle().parse(text) {
                return date
            }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not an ISO 8601 time"))
        }
        return decoder
    }

    static func roomEvent(from data: Data) -> RoomEvent? {
        struct Envelope: Decodable {
            let event: String
        }
        struct Full: Decodable {
            let message: Message
        }
        struct Removed: Decodable {
            struct Reference: Decodable {
                let id: Int
            }
            let message: Reference
        }

        let decoder = decoder()
        guard let envelope = try? decoder.decode(Envelope.self, from: data) else { return nil }
        switch envelope.event {
        case "created":
            return (try? decoder.decode(Full.self, from: data)).map { .created($0.message) }
        case "updated":
            return (try? decoder.decode(Full.self, from: data)).map { .updated($0.message) }
        case "removed":
            return (try? decoder.decode(Removed.self, from: data)).map { .removed(messageID: $0.message.id) }
        default:
            return nil
        }
    }
}

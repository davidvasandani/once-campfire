import Foundation
import Observation

/// One room's messages: history, sending, and live changes.
///
/// A message can reach the app three ways (the answer to a send, a live
/// event, a catch-up page). Messages are kept by id and the person's own
/// unsent ones by the id the app chose for them, so each shows once.
@MainActor
@Observable
final class ConversationModel {
    enum Phase: Equatable {
        case loading
        case loaded
        case failed
    }

    enum Connection: Equatable {
        case connecting
        case live
        case reconnecting
    }

    struct Pending: Equatable, Identifiable {
        let id: String
        let body: String
        var failed = false
    }

    let room: Room
    private(set) var messages: [Message] = []
    private(set) var pending: [Pending] = []
    private(set) var phase: Phase = .loading
    private(set) var connection: Connection = .connecting
    private(set) var hasOlder = false
    private(set) var isLoadingOlder = false
    /// The person was removed from the room. Nothing of it is kept.
    private(set) var accessLost = false

    private let api: CampfireAPI
    private let cable: CableClient
    private let onSessionExpired: @MainActor () -> Void
    private let onAccessLost: @MainActor (Int) -> Void
    private var byID: [Int: Message] = [:]

    init(
        room: Room, api: CampfireAPI, cable: CableClient,
        onSessionExpired: @escaping @MainActor () -> Void,
        onAccessLost: @escaping @MainActor (Int) -> Void
    ) {
        self.room = room
        self.api = api
        self.cable = cable
        self.onSessionExpired = onSessionExpired
        self.onAccessLost = onAccessLost
    }

    /// Loads the latest page, then follows the room until the task is
    /// cancelled (the view goes away) or access ends.
    func run() async {
        await loadLatest()

        for await event in cable.events(roomID: room.id) {
            if accessLost { break }
            switch event {
            case .subscribed:
                connection = .live
                await catchUp()
            case .room(.created(let message)), .room(.updated(let message)):
                upsert([message])
            case .room(.removed(let id)):
                byID[id] = nil
                publish()
            case .rejected:
                loseAccess()
            case .disconnected(let established):
                connection = .reconnecting
                // A connection the server never answered may be a session
                // that has ended; a request settles which.
                if !established { await verifySession() }
            }
            if accessLost { break }
        }
    }

    func loadLatest() async {
        await perform {
            let page = try await api.messages(roomID: room.id)
            byID = [:]
            hasOlder = page.count >= CampfireAPI.pageSize
            upsert(page)
            phase = .loaded
        } onFailure: {
            if messages.isEmpty { phase = .failed }
        }
    }

    func loadOlder() async {
        guard hasOlder, !isLoadingOlder, let oldest = messages.first else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }

        await perform {
            let page = try await api.messages(roomID: room.id, page: .before(oldest.id))
            hasOlder = page.count >= CampfireAPI.pageSize
            upsert(page)
        } onFailure: {}
    }

    /// Returns false when there was nothing to send.
    @discardableResult
    func send(_ text: String) async -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !accessLost else { return false }

        let item = Pending(id: UUID().uuidString.lowercased(), body: body)
        pending.append(item)
        await deliver(item)
        return true
    }

    /// Sends again under the same id, so a message the server did receive
    /// is not posted twice.
    func retry(_ id: String) async {
        guard let index = pending.firstIndex(where: { $0.id == id }), pending[index].failed else { return }
        pending[index].failed = false
        await deliver(pending[index])
    }

    func discard(_ id: String) {
        pending.removeAll { $0.id == id && $0.failed }
    }

    // MARK: Internals

    private func deliver(_ item: Pending) async {
        await perform {
            let message = try await api.send(roomID: room.id, body: item.body, clientMessageID: item.id)
            upsert([message])
        } onFailure: {
            if let index = pending.firstIndex(where: { $0.id == item.id }) {
                pending[index].failed = true
            }
        }
    }

    /// Everything after the newest message held, page by page.
    private func catchUp() async {
        guard phase == .loaded, let newest = messages.last else {
            await loadLatest()
            return
        }

        var anchor = newest.id
        for _ in 0..<50 {
            var page: [Message] = []
            var anchorGone = false
            var failed = false
            await perform {
                page = try await api.messages(roomID: room.id, page: .after(anchor))
            } onFailure: { error in
                if error == .messageNotFound { anchorGone = true } else { failed = true }
            }

            if anchorGone {
                // The message paged from was deleted meanwhile. Start over.
                await loadLatest()
                return
            }
            if failed || accessLost { return }

            upsert(page)
            guard page.count >= CampfireAPI.pageSize, let last = page.last else { return }
            anchor = last.id
        }
    }

    private func verifySession() async {
        await perform {
            _ = try await api.identity()
        } onFailure: {}
    }

    private func upsert(_ incoming: [Message]) {
        guard !incoming.isEmpty, !accessLost else { return }
        for message in incoming {
            byID[message.id] = message
        }
        let delivered = Set(incoming.map(\.clientMessageId))
        pending.removeAll { delivered.contains($0.id) }
        publish()
    }

    private func publish() {
        messages = byID.values.sorted {
            $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt
        }
    }

    private func loseAccess() {
        guard !accessLost else { return }
        accessLost = true
        byID = [:]
        messages = []
        pending = []
        hasOlder = false
        onAccessLost(room.id)
    }

    /// Runs a request, routing the two failures that end the conversation.
    private func perform(_ work: () async throws -> Void, onFailure: (APIError) -> Void) async {
        do {
            try await work()
        } catch APIError.sessionExpired {
            onSessionExpired()
        } catch APIError.roomNotFound {
            loseAccess()
        } catch let error as APIError {
            onFailure(error)
        } catch is CancellationError {
        } catch {
            onFailure(.server)
        }
    }

    private func perform(_ work: () async throws -> Void, onFailure: () -> Void) async {
        await perform(work) { (_: APIError) in onFailure() }
    }
}

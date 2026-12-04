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
    /// The newest message a fetched page ended on, which is where catch-up
    /// resumes. Only pages move it. Live events and the answers to sends
    /// don't: they can arrive out of order, with other messages missing
    /// behind them.
    private var syncedThrough: Int?
    /// True once a catch-up has succeeded on the current subscription, so
    /// false at first and again after every disconnection.
    private var caughtUp = false
    /// Edits to messages not loaded yet, newest per message, for when a
    /// page that holds an older copy arrives.
    private var unloadedEdits: [Int: Message] = [:]
    /// Messages that arrived, live or as the answer to a send, while a
    /// snapshot of the room was on its way. The snapshot may predate them,
    /// and nothing replays them.
    private var arrivedDuringReload: [Message]?
    private var isCatchingUp = false
    private var retry: Task<Void, Never>?
    /// How long after a failed catch-up to try again.
    var retryDelay: Duration = .seconds(3)
    /// Messages known to be deleted. An answer still on its way can't bring
    /// one back.
    private var removed: Set<Int> = []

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
        // Coming back to a room already loaded (the app was in the
        // background) keeps what is held, so catch-up resumes from where it
        // was and fetches everything posted since, however much.
        if phase != .loaded { await loadLatest() }
        connection = .connecting
        caughtUp = false

        for await event in cable.events(roomID: room.id) {
            if accessLost { break }
            switch event {
            case .subscribed:
                connection = .live
                await catchUp()
            case .room(.created(let message)):
                upsert([message])
                arrivedDuringReload?.append(message)
                // An earlier catch-up failed. Try again rather than trust
                // that nothing is missing behind this message.
                if !caughtUp { await catchUp() }
            case .room(.updated(let message)):
                // An edit to a message older than what is loaded would
                // otherwise become the point older pages are asked from.
                // It is kept aside instead, in case a page already on its
                // way holds the earlier text.
                if byID[message.id] != nil {
                    upsert([message])
                    arrivedDuringReload?.append(message)
                } else {
                    if unloadedEdits.count >= 500 { unloadedEdits.removeAll() }
                    unloadedEdits[message.id] = message
                }
            case .room(.removed(let id)):
                removed.insert(id)
                byID[id] = nil
                publish()
            case .rejected:
                loseAccess()
            case .disconnected(let established):
                connection = .reconnecting
                caughtUp = false
                retry?.cancel()
                // A connection the server never answered may be a session
                // that has ended; a request settles which.
                if !established { await verifySession() }
            }
            if accessLost { break }
        }
        retry?.cancel()
    }

    /// Returns whether the page was fetched.
    @discardableResult
    func loadLatest() async -> Bool {
        var loaded = false
        let outermost = arrivedDuringReload == nil
        if outermost { arrivedDuringReload = [] }
        defer { if outermost { arrivedDuringReload = nil } }

        await perform {
            let page = try await api.messages(roomID: room.id)
            let live = arrivedDuringReload ?? []
            byID = [:]
            syncedThrough = page.last?.id
            hasOlder = page.count >= CampfireAPI.pageSize
            upsert(page + live)
            // Also when the page is empty: what was shown is gone.
            publish()
            phase = .loaded
            loaded = true
        } onFailure: {
            if messages.isEmpty { phase = .failed }
        }
        return loaded
    }

    func loadOlder() async {
        guard hasOlder, !isLoadingOlder else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        // Everything loaded was deleted, so there is nothing to page from.
        guard let oldest = messages.first else {
            await loadLatest()
            return
        }

        var anchorGone = false
        await perform {
            let page = try await api.messages(roomID: room.id, page: .before(oldest.id))
            hasOlder = page.count >= CampfireAPI.pageSize
            upsert(page)
        } onFailure: { error in
            anchorGone = error == .messageNotFound
        }
        // The oldest message shown was deleted meanwhile, so there is
        // nothing to page from. Start again from the latest.
        if anchorGone { await loadLatest() }
    }

    /// What the server accepts, counted as it counts.
    static let maxBodyLength = 10_000

    func canSend(_ text: String) -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !body.isEmpty && body.unicodeScalars.count <= Self.maxBodyLength && !accessLost
    }

    func isTooLong(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count > Self.maxBodyLength
    }

    /// Returns false when there was nothing to send.
    @discardableResult
    func send(_ text: String) async -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend(text) else { return false }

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
            arrivedDuringReload?.append(message)
        } onFailure: {
            if let index = pending.firstIndex(where: { $0.id == item.id }) {
                pending[index].failed = true
            }
        }
    }

    /// Everything after the last fetched page, page by page. A failure is
    /// tried again after a pause, and sooner if another message arrives.
    private func catchUp() async {
        guard !isCatchingUp else { return }
        isCatchingUp = true
        defer { isCatchingUp = false }

        caughtUp = await fetchMissed() ? await refreshLatestPage() : false
        if !caughtUp, !accessLost { scheduleRetry() }
    }

    /// Catch-up brings what was posted. This brings what changed: the
    /// latest page again, so a message edited or deleted while the app was
    /// connecting or away is corrected. Older pages are corrected the next
    /// time the room is opened.
    private func refreshLatestPage() async -> Bool {
        var refreshed = false
        let outermost = arrivedDuringReload == nil
        if outermost { arrivedDuringReload = [] }
        defer { if outermost { arrivedDuringReload = nil } }

        await perform {
            let page = try await api.messages(roomID: room.id)
            // What the page has, and what arrived while it was on its way,
            // is current. Anything else held from the page's start onward
            // was deleted. A short page is the whole room, so it starts at
            // the beginning.
            let current = Set(page.map(\.id)).union((arrivedDuringReload ?? []).map(\.id))
            let wholeRoom = page.count < CampfireAPI.pageSize
            for message in messages where !current.contains(message.id) {
                if wholeRoom || page.first.map({ !precedes(message, $0) }) == true { byID[message.id] = nil }
            }
            if wholeRoom { hasOlder = false }
            upsert(page)
            publish()
            refreshed = true
        } onFailure: {}
        return refreshed
    }

    private func precedes(_ a: Message, _ b: Message) -> Bool {
        a.createdAt == b.createdAt ? a.id < b.id : a.createdAt < b.createdAt
    }

    /// Returns whether everything up to now has been fetched.
    private func fetchMissed() async -> Bool {
        guard phase == .loaded, var anchor = syncedThrough else {
            return await loadLatest()
        }

        while !Task.isCancelled {
            var page: [Message] = []
            var anchorGone = false
            var failed = false
            await perform {
                page = try await api.messages(roomID: room.id, page: .after(anchor))
            } onFailure: { error in
                if error == .messageNotFound { anchorGone = true } else { failed = true }
            }

            if anchorGone {
                // The message paged from was deleted meanwhile. Page from
                // the one before it instead; with none left, start over.
                removed.insert(anchor)
                byID[anchor] = nil
                publish()
                // Only an earlier one will do: a newer message, such as the
                // answer to a send, has the gap behind it.
                guard let earlier = messages.last(where: { $0.id < anchor })?.id else {
                    return await loadLatest()
                }
                anchor = earlier
                syncedThrough = earlier
                continue
            }
            if failed || accessLost { return false }

            upsert(page)
            if let last = page.last {
                anchor = last.id
                syncedThrough = last.id
            }
            if page.count < CampfireAPI.pageSize { return true }
        }
        return false
    }

    private func scheduleRetry() {
        retry?.cancel()
        retry = Task { [weak self, retryDelay] in
            try? await Task.sleep(for: retryDelay)
            guard !Task.isCancelled, let self, !self.caughtUp, self.connection == .live else { return }
            await self.catchUp()
        }
    }

    private func verifySession() async {
        await perform {
            _ = try await api.identity()
        } onFailure: {}
    }

    private func upsert(_ incoming: [Message]) {
        guard !incoming.isEmpty, !accessLost else { return }
        for var message in incoming where !removed.contains(message.id) {
            // An answer that set out before a live edit must not undo it.
            if let held = byID[message.id], held.updatedAt > message.updatedAt { continue }
            if let edit = unloadedEdits.removeValue(forKey: message.id), edit.updatedAt > message.updatedAt {
                message = edit
            }
            byID[message.id] = message
        }
        let delivered = Set(incoming.map(\.clientMessageId))
        pending.removeAll { delivered.contains($0.id) }
        publish()
    }

    private func publish() {
        messages = byID.values.sorted(by: precedes)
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

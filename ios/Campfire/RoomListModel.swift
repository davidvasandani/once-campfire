import Foundation
import Observation

/// The rooms the person belongs to, as the server lists them.
@MainActor
@Observable
final class RoomListModel {
    enum Phase: Equatable {
        case loading
        case loaded
        /// Nothing to show and the last attempt failed.
        case failed
    }

    private(set) var rooms: [Room] = []
    private(set) var phase: Phase = .loading
    /// True when a refresh failed but an earlier list is still shown.
    private(set) var isStale = false

    /// Counts rooms removed for lost access, so an answer that set out
    /// before a removal can be told from one that came after.
    private var removals = 0
    private let api: CampfireAPI
    private let onSessionExpired: @MainActor () -> Void

    init(api: CampfireAPI, onSessionExpired: @escaping @MainActor () -> Void) {
        self.api = api
        self.onSessionExpired = onSessionExpired
    }

    var sharedRooms: [Room] { rooms.filter { !$0.isDirect } }
    var directRooms: [Room] { rooms.filter(\.isDirect) }

    func load() async {
        do {
            var fetched: [Room] = []
            // A list asked for before a room was removed may still name it.
            for _ in 0..<3 {
                let before = removals
                fetched = try await api.rooms()
                if removals == before { break }
            }
            rooms = fetched
            phase = .loaded
            isStale = false
        } catch APIError.sessionExpired {
            onSessionExpired()
        } catch is CancellationError {
        } catch {
            if rooms.isEmpty { phase = .failed } else { isStale = true }
        }
    }

    /// The room is open on this device, so it is read.
    func markRead(_ roomID: Int) {
        if let index = rooms.firstIndex(where: { $0.id == roomID }) {
            rooms[index].unread = false
        }
    }

    /// The person is no longer a member.
    func remove(_ roomID: Int) {
        removals += 1
        rooms.removeAll { $0.id == roomID }
    }
}

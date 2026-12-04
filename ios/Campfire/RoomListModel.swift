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
            rooms = try await api.rooms()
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
        rooms.removeAll { $0.id == roomID }
    }
}

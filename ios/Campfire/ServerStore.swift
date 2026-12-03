import Foundation

/// Persists the one saved server origin. This key is the app's entire
/// persistent state: no cookies, tokens, redirect URLs or page content are
/// ever stored here (FR-004, principle 23).
struct ServerStore {
    static let key = "campfire.serverOrigin"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The saved origin, re-validated on every load. A stored value that no
    /// longer validates returns `nil` and is never loaded.
    func load() -> ServerOrigin? {
        // `string(forKey:)` would turn a stored number into text, so only a
        // real String is accepted.
        guard let text = defaults.object(forKey: Self.key) as? String else { return nil }
        return try? ServerAddress.parse(text).get()
    }

    /// Whether anything non-empty is stored under the key, valid or not. Lets
    /// launch tell "no server yet" from "saved value is no longer valid".
    /// An empty string (as set by `-campfire.serverOrigin ""`) means no server.
    var hasSavedValue: Bool {
        guard let value = defaults.object(forKey: Self.key) else { return false }
        if let text = value as? String {
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return true
    }

    func save(_ origin: ServerOrigin) {
        defaults.set(origin.url.absoluteString, forKey: Self.key)
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
    }
}

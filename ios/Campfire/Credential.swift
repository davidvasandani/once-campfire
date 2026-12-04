import Foundation
import Security

/// What the app holds for one server: its own Campfire session, and the
/// person's Cloudflare Access token when the server is behind Access. This
/// is the only secret the app has, and Keychain is the only place it is
/// kept. It is never logged, shown, or put in a URL.
struct Credential: Codable, Equatable, Sendable {
    let sessionToken: String
    let accessToken: String?
}

protocol CredentialStoring: Sendable {
    func load(for origin: ServerOrigin) -> Credential?
    /// Returns false when the credential could not be stored.
    @discardableResult
    func save(_ credential: Credential, for origin: ServerOrigin) -> Bool
    func delete(for origin: ServerOrigin)
}

/// One generic-password item per server origin. The item never leaves this
/// device (no iCloud Keychain, no backup restore to another device) and is
/// readable after the first unlock, so a relaunch in the background still
/// finds it.
struct KeychainCredentialStore: CredentialStoring {
    var service = "dev.vasandani.campfire.session"

    func load(for origin: ServerOrigin) -> Credential? {
        var query = baseQuery(for: origin)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Credential.self, from: data)
    }

    @discardableResult
    func save(_ credential: Credential, for origin: ServerOrigin) -> Bool {
        guard let data = try? JSONEncoder().encode(credential) else { return false }
        delete(for: origin)

        var attributes = baseQuery(for: origin)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    func delete(for origin: ServerOrigin) {
        SecItemDelete(baseQuery(for: origin) as CFDictionary)
    }

    private func baseQuery(for origin: ServerOrigin) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: origin.url.absoluteString,
            kSecAttrSynchronizable as String: false,
        ]
    }
}

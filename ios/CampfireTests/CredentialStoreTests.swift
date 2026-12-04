import XCTest
@testable import Campfire

/// Runs against the real Keychain of the test host app.
final class CredentialStoreTests: XCTestCase {
    private var store: KeychainCredentialStore!
    private let origin = Fixture.origin
    private let other = try! ServerAddress.parse("https://other.example.com").get()

    override func setUp() {
        super.setUp()
        store = KeychainCredentialStore(service: "dev.vasandani.campfire.tests.\(UUID().uuidString)")
    }

    override func tearDown() {
        store.delete(for: origin)
        store.delete(for: other)
        super.tearDown()
    }

    func testNothingStoredAtFirst() {
        XCTAssertNil(store.load(for: origin))
    }

    func testSavesAndLoadsPerServer() {
        let credential = Credential(sessionToken: "one", accessToken: Fixture.accessToken)
        XCTAssertTrue(store.save(credential, for: origin))

        XCTAssertEqual(store.load(for: origin), credential)
        XCTAssertNil(store.load(for: other))
    }

    func testSaveReplaces() {
        store.save(Credential(sessionToken: "one", accessToken: nil), for: origin)
        store.save(Credential(sessionToken: "two", accessToken: nil), for: origin)

        XCTAssertEqual(store.load(for: origin)?.sessionToken, "two")
    }

    func testDeleteRemovesOnlyThatServer() {
        store.save(Credential(sessionToken: "one", accessToken: nil), for: origin)
        store.save(Credential(sessionToken: "two", accessToken: nil), for: other)

        store.delete(for: origin)

        XCTAssertNil(store.load(for: origin))
        XCTAssertEqual(store.load(for: other)?.sessionToken, "two")
    }

    func testItemStaysOnThisDevice() {
        store.save(Credential(sessionToken: "one", accessToken: nil), for: origin)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: store.service,
            kSecAttrAccount as String: origin.url.absoluteString,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnAttributes as String: true,
        ]
        var item: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &item), errSecSuccess)
        let attributes = item as? [String: Any]
        XCTAssertEqual(attributes?[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertEqual(attributes?[kSecAttrSynchronizable as String] as? Bool ?? false, false)
    }

    func testNothingIsWrittenToUserDefaults() {
        store.save(Credential(sessionToken: "findme-session", accessToken: "findme.access.token"), for: origin)

        let dump = String(describing: UserDefaults.standard.dictionaryRepresentation())
        XCTAssertFalse(dump.contains("findme"))
    }
}

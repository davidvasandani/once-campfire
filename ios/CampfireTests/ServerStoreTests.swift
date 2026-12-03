import XCTest
@testable import Campfire

final class ServerStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var store: ServerStore!

    override func setUp() {
        super.setUp()
        suiteName = "ServerStoreTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        store = ServerStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        store = nil
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    private func origin(_ text: String) throws -> ServerOrigin {
        try ServerAddress.parse(text).get()
    }

    func testEmptyStoreLoadsNothing() {
        XCTAssertNil(store.load())
        XCTAssertFalse(store.hasSavedValue)
    }

    func testSaveThenLoadRoundTrips() throws {
        let saved = try origin("https://chat.teemay.org")
        store.save(saved)
        XCTAssertEqual(store.load(), saved)
        XCTAssertEqual(defaults.string(forKey: ServerStore.key), "https://chat.teemay.org")
    }

    func testSaveReplacesPreviousOrigin() throws {
        store.save(try origin("https://a.example.com"))
        store.save(try origin("https://b.example.com:8443"))
        XCTAssertEqual(store.load()?.url.absoluteString, "https://b.example.com:8443")
    }

    func testClearRemovesTheKey() throws {
        store.save(try origin("https://chat.teemay.org"))
        store.clear()
        XCTAssertNil(store.load())
        XCTAssertNil(defaults.object(forKey: ServerStore.key))
        XCTAssertFalse(store.hasSavedValue)
    }

    /// Whatever `parse` accepts must load again: the longest scheme-less
    /// address that parses still round-trips.
    func testLongestSchemelessAddressRoundTrips() throws {
        let host = ServerAddressTests.longHost(bytes: ServerAddress.maxBytes - "https://".utf8.count)
        let saved = try origin(host)
        store.save(saved)
        XCTAssertEqual(store.load(), saved)
    }

    func testStoredInvalidValueLoadsAsNil() {
        defaults.set("http://chat.teemay.org", forKey: ServerStore.key)
        XCTAssertNil(store.load())
        XCTAssertTrue(store.hasSavedValue)
    }

    func testStoredValueWithCredentialsLoadsAsNil() {
        defaults.set("https://user:pass@chat.teemay.org", forKey: ServerStore.key)
        XCTAssertNil(store.load())
    }

    func testStoredNonStringLoadsAsNil() {
        defaults.set(42, forKey: ServerStore.key)
        XCTAssertNil(store.load())
        XCTAssertTrue(store.hasSavedValue)
    }

    func testStoredEmptyStringMeansNoServer() {
        defaults.set("", forKey: ServerStore.key)
        XCTAssertNil(store.load())
        XCTAssertFalse(store.hasSavedValue)
    }

    func testOnlyTheOriginKeyIsWritten() throws {
        let before = Set(defaults.dictionaryRepresentation().keys)
        store.save(try origin("https://chat.teemay.org"))
        let added = Set(defaults.dictionaryRepresentation().keys).subtracting(before)
        XCTAssertEqual(added, [ServerStore.key])
    }
}

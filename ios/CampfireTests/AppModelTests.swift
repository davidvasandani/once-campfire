import XCTest
@testable import Campfire

/// Records calls and checks that the saved origin is still present when
/// clearing starts (invariant 3: clear website data before the store).
@MainActor
final class FakeClearer: WebsiteDataClearing {
    private(set) var calls = 0
    private(set) var storeHadValueWhenCalled: [Bool] = []
    var defaults: UserDefaults?

    func clearWebsiteData() async {
        calls += 1
        storeHadValueWhenCalled.append(defaults?.string(forKey: ServerStore.key) != nil)
        await Task.yield()
    }
}

/// A clearer that stays suspended until `finish()`, to act while Forget is
/// in progress.
@MainActor
final class SuspendedClearer: WebsiteDataClearing {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var started = false

    func clearWebsiteData() async {
        started = true
        await withCheckedContinuation { continuation = $0 }
    }

    func finish() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
final class AppModelTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var store: ServerStore!
    private var clearer: FakeClearer!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "AppModelTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        store = ServerStore(defaults: defaults)
        clearer = FakeClearer()
        clearer.defaults = defaults
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        clearer = nil
        store = nil
        defaults = nil
        suiteName = nil
        try await super.tearDown()
    }

    private func makeModel() -> AppModel {
        let model = AppModel(store: store, clearer: clearer)
        model.launch()
        return model
    }

    private func origin(_ text: String) throws -> ServerOrigin {
        try ServerAddress.parse(text).get()
    }

    /// Invariant 1: any origin in a state passed `ServerAddress.parse`.
    private func assertOriginIsValid(_ model: AppModel, file: StaticString = #filePath, line: UInt = #line) {
        let carried: ServerOrigin?
        switch model.state {
        case .addressPrompt: carried = nil
        case .browsing(let o): carried = o
        case .serverHome(let o, _): carried = o
        }
        if let carried {
            XCTAssertEqual(try? ServerAddress.parse(carried.url.absoluteString).get(), carried, file: file, line: line)
        }
    }

    // MARK: US1 — launch and connect

    func testLaunchWithNoSavedOriginShowsEmptyPrompt() {
        let model = makeModel()
        XCTAssertEqual(model.state, .addressPrompt(nil))
    }

    func testConnectValidSavesAndBrowses() throws {
        let model = makeModel()
        model.connect("https://chat.teemay.org")
        XCTAssertEqual(model.state, .browsing(try origin("https://chat.teemay.org")))
        XCTAssertEqual(defaults.string(forKey: ServerStore.key), "https://chat.teemay.org")
        assertOriginIsValid(model)
    }

    func testConnectNormalizesBeforeSaving() {
        let model = makeModel()
        model.connect("  Chat.Teemay.ORG/ ")
        XCTAssertEqual(defaults.string(forKey: ServerStore.key), "https://chat.teemay.org")
    }

    /// Invariant 2: an invalid connect never writes the store or browses.
    func testConnectInvalidStaysOnPromptWithoutWriting() {
        let model = makeModel()
        let cases: [(String, AddressError)] = [
            ("", .empty),
            ("http://chat.teemay.org", .notHTTPS),
            ("https://user:pass@chat.teemay.org", .credentialsNotAllowed),
            ("https://chat.teemay.org/rooms/1", .notAnOrigin),
            ("https://", .missingHost),
            ("https://chat.teemay.org:65536", .malformed),
            ("https://" + String(repeating: "a", count: 3000), .tooLong),
        ]
        for (input, expected) in cases {
            model.connect(input)
            XCTAssertEqual(model.state, .addressPrompt(expected), "input class \(expected)")
            XCTAssertNil(defaults.object(forKey: ServerStore.key))
        }
    }

    func testInvalidConnectDoesNotReplaceAnExistingSavedOrigin() throws {
        store.save(try origin("https://chat.teemay.org"))
        let model = makeModel()
        model.safariDone()
        model.changeServer()
        model.connect("http://evil.example")
        XCTAssertEqual(model.state, .addressPrompt(.notHTTPS))
        XCTAssertEqual(defaults.string(forKey: ServerStore.key), "https://chat.teemay.org")
    }

    func testMalformedIPDoesNotReplaceAnExistingSavedOrigin() throws {
        store.save(try origin("https://chat.teemay.org"))
        let model = makeModel()
        model.safariDone()
        model.changeServer()
        model.connect("999.999.999.999")
        XCTAssertEqual(model.state, .addressPrompt(.malformed))
        XCTAssertEqual(defaults.string(forKey: ServerStore.key), "https://chat.teemay.org")
    }

    func testOutOfRangePortDoesNotReplaceAnExistingSavedOrigin() throws {
        store.save(try origin("https://chat.teemay.org"))
        let model = makeModel()
        model.safariDone()
        model.changeServer()
        model.connect("https://chat.example.com:65536")
        XCTAssertEqual(model.state, .addressPrompt(.malformed))
        XCTAssertEqual(defaults.string(forKey: ServerStore.key), "https://chat.teemay.org")
    }

    func testInitialLoadSuccessThenDoneShowsOpen() throws {
        let model = makeModel()
        model.connect("https://chat.teemay.org")
        model.initialLoad(success: true)
        model.safariDone()
        XCTAssertEqual(model.state, .serverHome(try origin("https://chat.teemay.org"), loadFailed: false))
    }

    func testInitialLoadFailureThenDoneShowsRetry() throws {
        let model = makeModel()
        model.connect("https://chat.teemay.org")
        model.initialLoad(success: false)
        XCTAssertEqual(model.state, .browsing(try origin("https://chat.teemay.org")))
        model.safariDone()
        XCTAssertEqual(model.state, .serverHome(try origin("https://chat.teemay.org"), loadFailed: true))
    }

    func testDoneBeforeInitialLoadReportsNoFailure() throws {
        let model = makeModel()
        model.connect("https://chat.teemay.org")
        model.safariDone()
        XCTAssertEqual(model.state, .serverHome(try origin("https://chat.teemay.org"), loadFailed: false))
    }

    func testRetryBrowsesAgainAndResetsFailure() throws {
        let model = makeModel()
        model.connect("https://chat.teemay.org")
        model.initialLoad(success: false)
        model.safariDone()
        model.retry()
        XCTAssertEqual(model.state, .browsing(try origin("https://chat.teemay.org")))
        model.safariDone()
        XCTAssertEqual(model.state, .serverHome(try origin("https://chat.teemay.org"), loadFailed: false))
    }

    func testOpenBrowsesAgain() throws {
        let model = makeModel()
        model.connect("https://chat.teemay.org")
        model.safariDone()
        let sessionBefore = model.browsingSession
        model.open()
        XCTAssertEqual(model.state, .browsing(try origin("https://chat.teemay.org")))
        XCTAssertNotEqual(model.browsingSession, sessionBefore, "open presents a new Safari view")
    }

    func testSafariDoneIsIdempotent() throws {
        let model = makeModel()
        model.connect("https://chat.teemay.org")
        model.safariDone()
        model.safariDone()
        XCTAssertEqual(model.state, .serverHome(try origin("https://chat.teemay.org"), loadFailed: false))
    }

    func testEventsOutsideTheirStateAreIgnored() {
        let model = makeModel()
        model.initialLoad(success: false)
        model.safariDone()
        model.open()
        model.retry()
        model.changeServer()
        XCTAssertEqual(model.state, .addressPrompt(nil))
    }

    /// Invariant 4: no state or error carries raw input.
    func testStateNeverCarriesRawInput() {
        let model = makeModel()
        for input in ["https://alice:hunter2@chat.teemay.org", "https://hunter2.example/?token=hunter2"] {
            model.connect(input)
            let described = String(describing: model.state)
            XCTAssertFalse(described.contains("hunter2"))
            XCTAssertFalse(described.contains("alice"))
        }
    }

    func testBrowsingStateHasNoPathOrQuery() throws {
        let model = makeModel()
        model.connect("https://chat.teemay.org/")
        guard case .browsing(let o) = model.state else { return XCTFail("expected browsing") }
        XCTAssertEqual(o.url.path, "")
        XCTAssertNil(o.url.query)
    }

    // MARK: US2 — saved origin at launch

    func testLaunchWithValidSavedOriginBrowsesImmediately() throws {
        store.save(try origin("https://chat.teemay.org"))
        let model = makeModel()
        XCTAssertEqual(model.state, .browsing(try origin("https://chat.teemay.org")))
        assertOriginIsValid(model)
    }

    func testLaunchWithStoredInvalidOriginPromptsAndNeverLoads() {
        defaults.set("http://chat.teemay.org", forKey: ServerStore.key)
        let model = makeModel()
        XCTAssertEqual(model.state, .addressPrompt(.storedAddressInvalid))
        XCTAssertEqual(defaults.string(forKey: ServerStore.key), "http://chat.teemay.org", "launch writes nothing")
    }

    func testLaunchWithStoredOutOfRangePortPromptsAndNeverLoads() {
        defaults.set("https://chat.teemay.org:70000", forKey: ServerStore.key)
        let model = makeModel()
        XCTAssertEqual(model.state, .addressPrompt(.storedAddressInvalid))
    }

    func testLaunchWithEmptyStoredStringIsNoServer() {
        defaults.set("", forKey: ServerStore.key)
        let model = makeModel()
        XCTAssertEqual(model.state, .addressPrompt(nil))
    }

    // MARK: US3 — change and forget

    func testChangeServerShowsPromptWithoutWriting() throws {
        store.save(try origin("https://chat.teemay.org"))
        let model = makeModel()
        model.safariDone()
        model.changeServer()
        XCTAssertEqual(model.state, .addressPrompt(nil))
        XCTAssertEqual(defaults.string(forKey: ServerStore.key), "https://chat.teemay.org")
        XCTAssertEqual(clearer.calls, 0, "change server does not clear website data")
    }

    func testCancelChangeReturnsToTheSameServerScreen() throws {
        store.save(try origin("https://chat.teemay.org"))
        let model = makeModel()
        model.initialLoad(success: false)
        model.safariDone()
        XCTAssertFalse(model.canCancelChange, "only offered on the prompt")
        model.changeServer()
        XCTAssertTrue(model.canCancelChange)
        model.connect("http://not-valid.example")
        XCTAssertTrue(model.canCancelChange, "a rejected address keeps Cancel")
        model.cancelChange()
        XCTAssertEqual(model.state, .serverHome(try origin("https://chat.teemay.org"), loadFailed: true))
        XCTAssertEqual(defaults.string(forKey: ServerStore.key), "https://chat.teemay.org")
        XCTAssertEqual(clearer.calls, 0)
        XCTAssertFalse(model.canCancelChange)
        model.cancelChange()
        XCTAssertEqual(model.state, .serverHome(try origin("https://chat.teemay.org"), loadFailed: true), "no-op off the prompt")
    }

    func testNoCancelOnPromptsNotOpenedByChangeServer() throws {
        XCTAssertFalse(makeModel().canCancelChange, "first launch")
        store.save(try origin("https://a.example.com"))
        let model = makeModel()
        model.safariDone()
        model.changeServer()
        model.connect("https://b.example.com")
        model.safariDone()
        model.changeServer()
        model.cancelChange()
        XCTAssertEqual(model.state, .serverHome(try origin("https://b.example.com"), loadFailed: false),
                       "Cancel returns to the server most recently connected")
    }

    func testChangeServerThenConnectLoadsNewServer() throws {
        store.save(try origin("https://a.example.com"))
        let model = makeModel()
        model.safariDone()
        model.changeServer()
        model.connect("https://b.example.com")
        XCTAssertEqual(model.state, .browsing(try origin("https://b.example.com")))
        XCTAssertEqual(defaults.string(forKey: ServerStore.key), "https://b.example.com")
    }

    /// Invariant 3: the clearer runs exactly once, before the store is cleared.
    func testForgetClearsWebsiteDataThenStore() async throws {
        store.save(try origin("https://chat.teemay.org"))
        let model = makeModel()
        model.safariDone()
        await model.forget()
        XCTAssertEqual(clearer.calls, 1)
        XCTAssertEqual(clearer.storeHadValueWhenCalled, [true])
        XCTAssertNil(defaults.object(forKey: ServerStore.key))
        XCTAssertEqual(model.state, .addressPrompt(nil))
        XCTAssertFalse(model.isForgetting)
    }

    func testForgetThenRelaunchShowsEmptyPrompt() async throws {
        store.save(try origin("https://chat.teemay.org"))
        let model = makeModel()
        model.safariDone()
        await model.forget()
        XCTAssertEqual(makeModel().state, .addressPrompt(nil))
    }

    func testConcurrentForgetClearsOnce() async throws {
        store.save(try origin("https://chat.teemay.org"))
        let model = makeModel()
        model.safariDone()
        async let first: Void = model.forget()
        async let second: Void = model.forget()
        _ = await (first, second)
        XCTAssertEqual(clearer.calls, 1)
    }

    func testForgetIsIgnoredOutsideServerHome() async throws {
        store.save(try origin("https://chat.teemay.org"))
        let model = makeModel()
        await model.forget()
        XCTAssertEqual(clearer.calls, 0)
        XCTAssertEqual(model.state, .browsing(try origin("https://chat.teemay.org")))
    }

    // MARK: Forget from the prompt for an invalid saved value

    func testInvalidSavedValueOffersForgetOnThePrompt() {
        defaults.set("http://chat.teemay.org", forKey: ServerStore.key)
        let model = makeModel()
        XCTAssertTrue(model.canForgetFromPrompt)
        model.connect("still not valid")
        XCTAssertNotEqual(model.state, .addressPrompt(.storedAddressInvalid))
        XCTAssertTrue(model.canForgetFromPrompt, "a typing error does not hide Forget")
        model.connect("https://chat.teemay.org")
        model.safariDone()
        model.changeServer()
        XCTAssertFalse(model.canForgetFromPrompt, "a valid connect replaced the invalid value")
    }

    func testForgetFromPromptClearsWebsiteDataThenInvalidValue() async {
        defaults.set("https://chat.teemay.org:", forKey: ServerStore.key)
        let model = makeModel()
        XCTAssertEqual(model.state, .addressPrompt(.storedAddressInvalid))
        await model.forget()
        XCTAssertEqual(clearer.calls, 1)
        XCTAssertEqual(clearer.storeHadValueWhenCalled, [true])
        XCTAssertNil(defaults.object(forKey: ServerStore.key))
        XCTAssertEqual(model.state, .addressPrompt(nil))
        XCTAssertFalse(model.canForgetFromPrompt)
        XCTAssertEqual(makeModel().state, .addressPrompt(nil))
    }

    func testForgetResetsThePromptDraft() async throws {
        defaults.set("http://chat.teemay.org", forKey: ServerStore.key)
        let model = makeModel()
        let before = model.promptReset
        model.connect("still not valid")
        XCTAssertEqual(model.promptReset, before, "a rejected Connect keeps the draft")
        await model.forget()
        XCTAssertNotEqual(model.promptReset, before, "Forget rebuilds the prompt, dropping the draft")
    }

    func testRejectedCredentialsClearThePromptDraft() {
        let model = makeModel()
        let before = model.promptReset
        model.connect("https://chat.example.com/rooms")
        XCTAssertEqual(model.promptReset, before, "other rejections keep the draft for correction")
        model.connect("https://alice:hunter2@chat.example.com")
        XCTAssertEqual(model.state, .addressPrompt(.credentialsNotAllowed))
        XCTAssertNotEqual(model.promptReset, before, "a pasted password is not left in the field")

        for input in ["http://alice:hunter2@chat.example.com", "ftp://alice:hunter2@chat.example.com",
                      "https://alice:hunter2@chat.example.com/path\u{7}", "https://alice:hunter2@" + String(repeating: "a", count: 2048)] {
            let previous = model.promptReset
            model.connect(input)
            guard case .addressPrompt(let error?) = model.state else { return XCTFail("expected a rejection") }
            XCTAssertNotEqual(error, .credentialsNotAllowed, "another check fails first: \(error)")
            XCTAssertNotEqual(model.promptReset, previous, "the draft is cleared whatever error is shown")
        }
    }

    func testPromptOffersNoForgetWithoutAnInvalidSavedValue() async throws {
        let empty = makeModel()
        XCTAssertFalse(empty.canForgetFromPrompt)
        await empty.forget()
        XCTAssertEqual(clearer.calls, 0, "nothing saved: Forget is not offered on the prompt")

        store.save(try origin("https://chat.teemay.org"))
        let model = makeModel()
        model.safariDone()
        model.changeServer()
        XCTAssertFalse(model.canForgetFromPrompt, "a valid saved server is forgotten from the server screen")
        await model.forget()
        XCTAssertEqual(clearer.calls, 0)
    }

    /// Connect while Forget (from the invalid-address prompt) is clearing is
    /// ignored, so Forget cannot delete a server saved in the meantime.
    func testConnectIsIgnoredWhileForgetting() async {
        defaults.set("http://chat.teemay.org", forKey: ServerStore.key)
        let suspended = SuspendedClearer()
        let model = AppModel(store: store, clearer: suspended)
        model.launch()
        XCTAssertTrue(model.canForgetFromPrompt)

        let forgetting = Task { await model.forget() }
        while !suspended.started { await Task.yield() }
        XCTAssertTrue(model.isForgetting)

        model.connect("https://chat.example.com")
        XCTAssertEqual(model.state, .addressPrompt(.storedAddressInvalid), "Connect ignored while forgetting")
        XCTAssertEqual(defaults.string(forKey: ServerStore.key), "http://chat.teemay.org", "nothing saved")

        suspended.finish()
        await forgetting.value
        XCTAssertEqual(model.state, .addressPrompt(nil))
        XCTAssertNil(defaults.object(forKey: ServerStore.key))

        model.connect("https://chat.example.com")
        XCTAssertEqual(defaults.string(forKey: ServerStore.key), "https://chat.example.com", "Connect works again")
    }
}

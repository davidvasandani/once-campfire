import XCTest
@testable import Campfire

/// Fixture table from `contracts/server-address.md` (SC-005). Every case is
/// pure and runs before any network request could happen.
final class ServerAddressTests: XCTestCase {
    private func origin(_ input: String, file: StaticString = #filePath, line: UInt = #line) -> String? {
        switch ServerAddress.parse(input) {
        case .success(let origin): return origin.url.absoluteString
        case .failure(let error):
            XCTFail("expected success for fixture, got \(error)", file: file, line: line)
            return nil
        }
    }

    private func error(_ input: String, file: StaticString = #filePath, line: UInt = #line) -> AddressError? {
        switch ServerAddress.parse(input) {
        case .success(let origin):
            XCTFail("expected rejection, got \(origin.url.absoluteString)", file: file, line: line)
            return nil
        case .failure(let error): return error
        }
    }

    // MARK: Accepted

    func testPlainHTTPSOrigin() {
        XCTAssertEqual(origin("https://chat.teemay.org"), "https://chat.teemay.org")
    }

    func testWhitespaceAndTrailingSlashAreTrimmed() {
        XCTAssertEqual(origin("  https://chat.teemay.org/  "), "https://chat.teemay.org")
        XCTAssertEqual(origin("\nhttps://chat.teemay.org\t"), "https://chat.teemay.org")
    }

    func testSchemelessInputGetsHTTPS() {
        XCTAssertEqual(origin("chat.teemay.org"), "https://chat.teemay.org")
    }

    func testSchemeAndHostAreLowercased() {
        XCTAssertEqual(origin("HTTPS://Chat.Teemay.ORG"), "https://chat.teemay.org")
    }

    func testExplicitPortIsKept() {
        XCTAssertEqual(origin("https://chat.example.com:8443"), "https://chat.example.com:8443")
    }

    func testPortRangeBoundsAreAccepted() {
        XCTAssertEqual(origin("https://chat.example.com:1"), "https://chat.example.com:1")
        XCTAssertEqual(origin("https://chat.example.com:65535"), "https://chat.example.com:65535")
        XCTAssertEqual(origin("chat.example.com:65535"), "https://chat.example.com:65535")
    }

    func testHostPropertyIsLowercased() throws {
        let parsed = try ServerAddress.parse("https://Chat.Teemay.ORG").get()
        XCTAssertEqual(parsed.host, "chat.teemay.org")
    }

    // MARK: Rejected

    func testEmpty() {
        XCTAssertEqual(error(""), .empty)
        XCTAssertEqual(error("   "), .empty)
        XCTAssertEqual(error("\n\t "), .empty)
    }

    func testNonHTTPSSchemes() {
        XCTAssertEqual(error("http://chat.teemay.org"), .notHTTPS)
        XCTAssertEqual(error("ftp://chat.teemay.org"), .notHTTPS)
        XCTAssertEqual(error("javascript://alert(1)"), .notHTTPS)
    }

    func testCredentialsAreRejected() {
        XCTAssertEqual(error("https://user:pass@chat.teemay.org"), .credentialsNotAllowed)
        XCTAssertEqual(error("https://user@chat.teemay.org"), .credentialsNotAllowed)
        XCTAssertEqual(error("user:pass@chat.teemay.org"), .credentialsNotAllowed)
    }

    func testMissingHost() {
        XCTAssertEqual(error("https://"), .missingHost)
        XCTAssertEqual(error("https:///rooms"), .missingHost)
    }

    func testPathQueryAndFragmentAreRejected() {
        XCTAssertEqual(error("https://chat.teemay.org/rooms/1"), .notAnOrigin)
        XCTAssertEqual(error("https://chat.teemay.org/?x=1"), .notAnOrigin)
        XCTAssertEqual(error("https://chat.teemay.org/#a"), .notAnOrigin)
    }

    func testOutOfRangePortsAreRejected() {
        XCTAssertEqual(error("https://chat.example.com:65536"), .malformed)
        XCTAssertEqual(error("chat.example.com:65536"), .malformed)
        XCTAssertEqual(error("https://chat.example.com:0"), .malformed)
        XCTAssertEqual(error("https://chat.example.com:99999999"), .malformed)
        XCTAssertEqual(error("https://chat.example.com:-1"), .malformed)
    }

    /// A bare `:` parses as "no port" in `URLComponents`; rebuilding the URL
    /// would silently drop it and open port 443.
    func testEmptyOrNonNumericExplicitPortsAreRejected() {
        XCTAssertEqual(error("https://chat.example.com:"), .malformed)
        XCTAssertEqual(error("https://chat.example.com:/"), .malformed)
        XCTAssertEqual(error("chat.example.com:"), .malformed)
        XCTAssertEqual(error("https://chat.example.com:+443"), .malformed)
        XCTAssertEqual(error("https://chat.example.com:44a"), .malformed)
        XCTAssertEqual(error("https://chat.example.com:\u{0663}"), .malformed)
    }

    func testIPv6HostWithoutPortIsNotAnExplicitPort() {
        XCTAssertEqual(origin("https://[::1]"), "https://[::1]")
        XCTAssertEqual(origin("https://[::1]:8443"), "https://[::1]:8443")
        XCTAssertEqual(error("https://[::1]:"), .malformed)
    }

    func testDNSNamesRequireNonemptyLabels() {
        for name in [".", ".example.com", "chat..example.com", "example.com.."] {
            XCTAssertEqual(error(name), .malformed)
        }
        XCTAssertNoThrow(try ServerAddress.parse("chat.example.com.").get())
    }

    func testValidIPLiteralsAreAccepted() {
        XCTAssertEqual(origin("https://192.168.0.10"), "https://192.168.0.10")
        XCTAssertEqual(origin("10.0.0.1:8443"), "https://10.0.0.1:8443")
        XCTAssertNoThrow(try ServerAddress.parse("https://192.168.0.10.").get(), "one trailing dot, as WHATWG allows")
        XCTAssertEqual(origin("https://[fe80::1]"), "https://[fe80::1]")
        XCTAssertEqual(origin("https://chat.123abc"), "https://chat.123abc", "not an IP: last label is not numeric")
        XCTAssertEqual(origin("https://chat.0xlab"), "https://chat.0xlab", "not an IP: 0x then non-hex")
    }

    /// `URLComponents` accepts these as hosts; Safari refuses them.
    func testMalformedIPLiteralsAreRejected() {
        XCTAssertEqual(error("https://999.999.999.999"), .malformed)
        XCTAssertEqual(error("https://999.999.999.999."), .malformed)
        XCTAssertEqual(error("https://127.1."), .malformed)
        XCTAssertEqual(error("https://1.2.3.256"), .malformed)
        XCTAssertEqual(error("1.2.3"), .malformed)
        XCTAssertEqual(error("https://1.2.3.4.5"), .malformed)
        XCTAssertEqual(error("https://chat.example.123"), .malformed)
        XCTAssertEqual(error("https://0x7f.1"), .malformed)
        XCTAssertEqual(error("https://chat.0x1f"), .malformed)
        XCTAssertEqual(error("https://0x7f000001"), .malformed)
        XCTAssertEqual(error("https://[::zz]"), .malformed)
        XCTAssertNotNil(error("https://[v1.example]"), "IPvFuture is not IPv6")
        XCTAssertNotNil(error("https://%3A%3A1"), "IPv6 needs literal brackets")
        XCTAssertNotNil(error("https://fe80%3A%3A1"), "IPv6 needs literal brackets")
        XCTAssertNotNil(error("https://[chat.example.com]"), "a bracketed name is not IPv6")
        XCTAssertNotNil(error("https://[192.168.0.1]"), "a bracketed IPv4 is not IPv6")
    }

    /// `URLComponents.host` decodes escapes; a decoded delimiter must not be
    /// re-escaped into a saved origin Safari cannot load.
    func testEscapedDelimitersInTheHostAreRejected() {
        for input in ["https://chat%2Fexample.com", "https://chat%3Fexample.com", "https://chat%23x.com",
                      "https://chat%40example.com", "https://chat%25example.com", "https://chat%5Cexample.com",
                      "https://chat%00example.com", "https://chat%7Fexample.com", "https://chat%20example.com"] {
            XCTAssertNotNil(error(input), input)
        }
        XCTAssertNoThrow(try ServerAddress.parse("https://bücher.example").get(),
                         "a non-ASCII name is allowed")
        XCTAssertNoThrow(try ServerAddress.parse("https://例え.テスト").get(), "a non-Latin name is allowed")
        XCTAssertNoThrow(try ServerAddress.parse("https://my_host.example.com").get(), "underscore is allowed")
        XCTAssertNoThrow(try ServerAddress.parse("https://xn--bcher-kva.example").get(), "valid Punycode (bücher)")
        XCTAssertNoThrow(try ServerAddress.parse("https://XN--BCHER-KVA.example").get(), "Punycode is case-insensitive")
    }

    /// Safari's IDNA step refuses these `xn--` labels.
    func testMalformedPunycodeLabelsAreRejected() {
        XCTAssertNotNil(error("https://xn--a.example"), "decodes to a control character")
        XCTAssertNotNil(error("https://xn--.example"), "empty")
        XCTAssertNotNil(error("https://xn--abc-.example"), "decodes to all-ASCII")
        XCTAssertNotNil(error("https://chat.xn--99999999999999999999.example"), "overflows")
        XCTAssertNotNil(error("https://xn--bcher-kv_.example"), "not a Punycode digit")
        XCTAssertEqual(ServerAddress.punycodeDecode("bcher-kva").map { String(String.UnicodeScalarView($0)) }, "bücher")
        XCTAssertEqual(ServerAddress.punycodeDecode("egbpdaj6bu4bxfgehfvwxn").map { String(String.UnicodeScalarView($0)) },
                       "\u{0644}\u{064A}\u{0647}\u{0645}\u{0627}\u{0628}\u{062A}\u{0643}\u{0644}\u{0645}\u{0648}\u{0634}\u{0639}\u{0631}\u{0628}\u{064A}\u{061F}",
                       "RFC 3492 sample (A) Arabic")
    }

    /// IDNA maps fullwidth digits and dots, so these are IPv4-like hosts
    /// (or contain delimiters) once normalized, as Safari sees them.
    func testHostsAreJudgedAfterIDNAMapping() {
        XCTAssertNotNil(error("https://chat.example%EF%BC%8E%EF%BC%91%EF%BC%92%EF%BC%93"), "fullwidth .123")
        XCTAssertNotNil(error("https://chat.example\u{FF0E}\u{FF11}\u{FF12}\u{FF13}"), "typed fullwidth .123")
        XCTAssertNotNil(error("https://chat.example\u{3002}123"), "ideographic full stop")
        XCTAssertNotNil(error("https://\u{FF19}\u{FF19}\u{FF19}.1.1.1"), "fullwidth 999.1.1.1")
        XCTAssertNotNil(error("https://chat%EF%BC%8Fexample.com"), "fullwidth solidus maps to /")
        XCTAssertNotNil(error("https://127.%C2%AD1"), "soft hyphen, which IDNA drops")
        XCTAssertNotNil(error("https://127.\u{200B}1"), "zero-width space")
        XCTAssertNotNil(error("https://127.1\u{FE0F}"), "variation selector")
        XCTAssertNotNil(error("https://chat%C2%AD.example.com"), "encoded format characters anywhere")
        XCTAssertNotNil(error("https://127.\u{00AD}1"), "raw soft hyphen: Foundation drops it, leaving 127.1")
        // Typed raw, Foundation's own IDNA drops the soft hyphen, so the saved
        // origin is the clean name Safari would also use.
        XCTAssertEqual(origin("https://chat\u{00AD}.example.com"), "https://chat.example.com")
        XCTAssertNoThrow(try ServerAddress.parse("https://\u{FF11}\u{FF10}.0.0.1").get(),
                         "fullwidth 10.0.0.1 is a valid IPv4 address once mapped")
    }

    func testGarbageTextIsNotAccepted() {
        if case .success = ServerAddress.parse("not a url at all") {
            XCTFail("garbage text must not parse as an origin")
        }
    }

    // MARK: Length limit (principle 12: reject, never truncate)

    func testOverlongInputIsRejected() {
        let host = String(repeating: "a", count: 2048)
        XCTAssertEqual(error("https://" + host), .tooLong)
    }

    func testExactly2048BytesIsNotTooLong() {
        let prefix = "https://"
        let suffix = ".example.com"
        let input = prefix + String(repeating: "a", count: 2048 - prefix.utf8.count - suffix.utf8.count) + suffix
        XCTAssertEqual(input.utf8.count, 2048)
        if case .failure(.tooLong) = ServerAddress.parse(input) {
            XCTFail("2048 bytes is within the limit")
        }
    }

    func testOneByteOverIsTooLong() {
        let prefix = "https://"
        let suffix = ".example.com"
        let input = prefix + String(repeating: "a", count: 2049 - prefix.utf8.count - suffix.utf8.count) + suffix
        XCTAssertEqual(input.utf8.count, 2049)
        XCTAssertEqual(error(input), .tooLong)
    }

    /// A host of `n` bytes made of 50-byte DNS labels, ending in example.com.
    static func longHost(bytes n: Int) -> String {
        let label = String(repeating: "a", count: 49) + "."
        let tail = "example.com"
        let body = n - tail.utf8.count
        return String(repeating: label, count: body / label.utf8.count)
            + String(repeating: "b", count: body % label.utf8.count) + tail
    }

    /// The saved URL gains `https://`, so a scheme-less input near the limit
    /// must be judged by the URL that would be saved, or the next launch
    /// rejects the app's own saved value.
    func testSchemelessInputIsLimitedByTheSavedURL() {
        let fits = Self.longHost(bytes: ServerAddress.maxBytes - "https://".utf8.count)
        XCTAssertEqual(origin(fits)?.utf8.count, ServerAddress.maxBytes)

        let over = Self.longHost(bytes: ServerAddress.maxBytes - "https://".utf8.count + 1)
        XCTAssertLessThanOrEqual(over.utf8.count, ServerAddress.maxBytes, "input alone is within the limit")
        XCTAssertEqual(error(over), .tooLong)
        XCTAssertEqual(error(Self.longHost(bytes: ServerAddress.maxBytes)), .tooLong)
    }

    func testLimitCountsUTF8BytesNotCharacters() {
        // 700 three-byte characters = 2100 bytes but only 700 characters.
        let input = "https://" + String(repeating: "\u{20AC}", count: 700)
        XCTAssertEqual(error(input), .tooLong)
    }

    func testSurroundingWhitespaceDoesNotCountTowardLimit() {
        let prefix = "https://"
        let suffix = ".example.com"
        let core = prefix + String(repeating: "a", count: 2048 - prefix.utf8.count - suffix.utf8.count) + suffix
        if case .failure(.tooLong) = ServerAddress.parse("   " + core + "   ") {
            XCTFail("the limit applies after trimming")
        }
    }

    // MARK: Messages never echo input (principle 13)

    func testMessagesAreFixedAndNeverEchoInput() {
        let secretInputs = [
            "https://alice:hunter2@chat.teemay.org",
            "http://hunter2.example",
            "https://hunter2.example/path?token=hunter2",
            "hunter2 hunter2",
        ]
        for input in secretInputs {
            guard case .failure(let error) = ServerAddress.parse(input) else {
                XCTFail("expected rejection")
                continue
            }
            XCTAssertFalse(error.message.contains("hunter2"))
            XCTAssertFalse(error.message.contains("alice"))
        }
    }

    func testEveryErrorHasTheContractMessage() {
        let expected: [AddressError: String] = [
            .empty: "Enter your Campfire server address.",
            .tooLong: "That address is too long.",
            .malformed: "That doesn't look like a web address.",
            .notHTTPS: "Use an https:// address.",
            .credentialsNotAllowed: "Remove the username or password from the address. Sign in on the server's page instead.",
            .missingHost: "The address needs a server name, like chat.example.com.",
            .notAnOrigin: "Enter just the server address, without a path.",
            .storedAddressInvalid: "The saved server address is no longer valid. Enter it again.",
        ]
        XCTAssertEqual(Set(expected.keys), Set(AddressError.allCases))
        for (error, message) in expected {
            XCTAssertEqual(error.message, message)
        }
    }

    func testParseNeverReturnsTheLaunchOnlyError() {
        for input in ["", "x", "https://", "http://a", "https://a/b", "a b c", "https://u@a"] {
            if case .failure(.storedAddressInvalid) = ServerAddress.parse(input) {
                XCTFail("storedAddressInvalid is produced only by the launch path")
            }
        }
    }
}

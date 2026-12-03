import Foundation
import WebURL

/// A validated `https://<host>[:<port>]` origin. Only `ServerAddress.parse`
/// creates one, so holding a `ServerOrigin` proves the value passed validation.
struct ServerOrigin: Equatable, Sendable {
    /// ASCII form, as saved and opened (`https://xn--ll-0ea.cat`).
    let url: URL
    /// For display: an internationalized name in Unicode (`l·l.cat`).
    let host: String

    fileprivate init(url: URL, host: String) {
        self.url = url
        self.host = host
    }
}

/// Why an address was rejected. Messages are fixed strings and never echo the
/// input, which could contain a password (principle 13).
enum AddressError: Error, Equatable, Hashable, CaseIterable, Sendable {
    case empty
    case tooLong
    case malformed
    case notHTTPS
    case credentialsNotAllowed
    case missingHost
    case notAnOrigin
    /// Produced only at launch, when the saved value no longer validates.
    case storedAddressInvalid

    var message: String {
        switch self {
        case .empty: "Enter your Campfire server address."
        case .tooLong: "That address is too long."
        case .malformed: "That doesn't look like a web address."
        case .notHTTPS: "Use an https:// address."
        case .credentialsNotAllowed: "Remove the username or password from the address. Sign in on the server's page instead."
        case .missingHost: "The address needs a server name, like chat.example.com."
        case .notAnOrigin: "Enter just the server address, without a path."
        case .storedAddressInvalid: "The saved server address is no longer valid. Enter it again."
        }
    }
}

enum ServerAddress {
    /// Maximum trimmed input length in UTF-8 bytes. Longer input is rejected,
    /// never truncated (principle 12).
    static let maxBytes = 2048

    /// TCP ports an explicit `:<port>` may name.
    static let validPorts = 1...65535

    /// Pure validation, applied in the order given in
    /// `contracts/server-address.md`. Runs before any network request.
    ///
    /// The host is parsed by WebURL, a WHATWG URL Standard implementation
    /// with UTS #46 IDNA (the host parser Safari follows), so this file does
    /// not model IDNA, Punycode or IP address syntax itself. The checks
    /// around it are input policy: what the member must type, which is
    /// stricter than what a browser would repair.
    static func parse(_ input: String) -> Result<ServerOrigin, AddressError> {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .failure(.empty) }
        if trimmed.utf8.count > maxBytes { return .failure(.tooLong) }

        let separatorBytes = Array("://".utf8)
        let candidate = trimmed.utf8.firstRange(of: separatorBytes) == nil ? "https://" + trimmed : trimmed
        // A WHATWG parser silently deletes tabs and newlines inside a URL;
        // refuse them, and other controls, instead.
        if candidate.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            return .failure(.malformed)
        }
        // The delimiters are ASCII, so the input is split as UTF-8 bytes, as
        // a URL parser reads it. Swift `Character`s would merge a delimiter
        // with a following combining mark (`/\u{301}`) and hide it.
        let bytes = Array(candidate.utf8)
        let separator = bytes.firstRange(of: separatorBytes)!
        guard text(bytes[..<separator.lowerBound]).lowercased() == "https" else {
            return .failure(.notHTTPS)
        }
        let afterScheme = bytes[separator.upperBound...]
        // The authority ends at the first `/`, `?`, `#` or `\` (a WHATWG
        // parser reads `\` as `/` in an https URL).
        let authorityEnd = afterScheme.firstIndex(where: { Array("/?#\\".utf8).contains($0) }) ?? afterScheme.endIndex
        let authority = afterScheme[..<authorityEnd]
        if authority.contains(UInt8(ascii: "@")) { return .failure(.credentialsNotAllowed) }
        let (hostBytes, portBytes) = splitHostAndPort(authority)
        if hostBytes.isEmpty { return .failure(.missingHost) }
        let hostText = text(hostBytes)
        let portText = portBytes.map(text)
        let rest = afterScheme[authorityEnd...]
        guard let url = WebURL(candidate), let host = url.host else {
            return .failure(.malformed)
        }
        if !(rest.isEmpty || rest.elementsEqual("/".utf8)) { return .failure(.notAnOrigin) }
        // The parser must agree that this is a bare origin before its
        // serialization is saved.
        guard url.username == nil, url.password == nil else { return .failure(.credentialsNotAllowed) }
        guard url.path == "/", url.query == nil, url.fragment == nil else { return .failure(.notAnOrigin) }

        // WHATWG accepts `:0`, reads a bare `:` as no port and drops `:443`,
        // so the typed port is checked as text: 1-65535 ASCII digits.
        if let portText {
            guard !portText.isEmpty, portText.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let port = Int(portText), validPorts.contains(port),
                  url.port == port || (url.port == nil && port == 443) else {
                return .failure(.malformed)
            }
        }

        let displayHost: String
        switch host {
        case .ipv4Address(let address):
            // WHATWG reads `127.1`, `0x7f.0.0.1` and `127.0.0.010` as IPv4
            // addresses; an address must be typed as a plain dotted quad.
            // Compatibility forms (fullwidth digits) and one trailing dot
            // are allowed, as for names.
            var typed = typedForm(of: hostText).unicodeScalars[...]
            if typed.last == "." { typed.removeLast() }
            guard String(String.UnicodeScalarView(typed)) == address.serialized else { return .failure(.malformed) }
            displayHost = address.serialized
        case .ipv6Address(let address):
            displayHost = "[\(address.serialized)]"
        case .domain(let domain):
            // A DNS name may end in one root dot; any other empty label
            // (`chat..example.com`, `.example.com`) is refused.
            let name = domain.serialized.hasSuffix(".") ? domain.serialized.dropLast() : domain.serialized[...]
            let labels = name.split(separator: ".", omittingEmptySubsequences: false)
            if labels.contains(where: \.isEmpty) { return .failure(.malformed) }
            // UTS #46 keeps a valid A-label unchanged, so a typed `xn--`
            // label must come back as typed. WebURL 0.4.2 predates the
            // UTS #46 15.1 rule that refuses an A-label decoding to ASCII
            // (`xn--abc-` would otherwise be saved as `abc`).
            var typed = typedForm(of: hostText).unicodeScalars[...]
            if typed.last == "." { typed.removeLast() }
            let typedLabels = typed.split(separator: ".", omittingEmptySubsequences: false)
                .map { String(String.UnicodeScalarView($0)) }
            for (index, label) in typedLabels.enumerated() where label.hasPrefix("xn--") {
                guard index < labels.count, labels[index] == label else { return .failure(.malformed) }
            }
            displayHost = domain.render(.uncheckedUnicodeString)
        default:
            return .failure(.malformed)
        }

        // The serialization is `https://<ASCII host>[:<port>]/`. The saved
        // value has no trailing slash and must pass this same check at the
        // next launch, so the limit also applies to it.
        let text = String(url.serialized().dropLast())
        guard text.utf8.count <= maxBytes else { return .failure(.tooLong) }
        guard let saved = URL(string: text) else { return .failure(.malformed) }
        return .success(ServerOrigin(url: saved, host: displayHost))
    }

    /// The typed host as IDNA first sees it: percent-decoded, compatibility
    /// mapped (fullwidth `１` is `1`), lowercased, ideographic full stops as
    /// dots, and without the characters UTS #46 ignores (soft hyphen,
    /// zero-width space, variation selectors: all Default_Ignorable code
    /// points), so none can hide an `xn--` prefix. Callers split it by
    /// Unicode scalar, because a `Character` can join a dot to a following
    /// mark or selector. Used only to compare with WebURL's result, never to
    /// accept.
    private static func typedForm(of hostText: String) -> String {
        let mapped = (hostText.removingPercentEncoding ?? hostText)
            .precomposedStringWithCompatibilityMapping
            .lowercased()
            .replacingOccurrences(of: "\u{3002}", with: ".")
            .replacingOccurrences(of: "\u{FF61}", with: ".")
        return String(String.UnicodeScalarView(mapped.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint }))
    }

    /// The host and, if the authority has an explicit `:<port>`, the bytes
    /// after the colon. A bracketed IPv6 host's own colons are skipped.
    private static func splitHostAndPort(_ authority: ArraySlice<UInt8>)
        -> (host: ArraySlice<UInt8>, port: ArraySlice<UInt8>?) {
        let hostEnd = authority.lastIndex(of: UInt8(ascii: "]")) ?? authority.startIndex
        guard let colon = authority[hostEnd...].lastIndex(of: UInt8(ascii: ":")) else { return (authority, nil) }
        return (authority[..<colon], authority[(colon + 1)...])
    }

    /// UTF-8 bytes cut at ASCII delimiters, back as text. Cutting there
    /// never splits a multi-byte character.
    private static func text(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes, as: UTF8.self)
    }
}

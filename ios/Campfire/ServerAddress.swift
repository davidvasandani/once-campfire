import Foundation

/// A validated `https://<host>[:<port>]` origin. Only `ServerAddress.parse`
/// creates one, so holding a `ServerOrigin` proves the value passed validation.
struct ServerOrigin: Equatable, Sendable {
    let url: URL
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
    static func parse(_ input: String) -> Result<ServerOrigin, AddressError> {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .failure(.empty) }
        if trimmed.utf8.count > maxBytes { return .failure(.tooLong) }

        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed

        guard let components = URLComponents(string: candidate) else {
            return .failure(.malformed)
        }
        guard components.scheme?.lowercased() == "https" else {
            return .failure(.notHTTPS)
        }
        if components.user != nil || components.password != nil
            || authority(of: candidate).contains("@") {
            return .failure(.credentialsNotAllowed)
        }
        guard let rawHost = components.host, !rawHost.isEmpty,
              rawHost.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return .failure(.missingHost)
        }
        let bracketed = authority(of: candidate).hasPrefix("[")
        if !hostIsUsable(rawHost, bracketed: bracketed) { return .failure(.malformed) }
        let path = components.percentEncodedPath
        if !(path.isEmpty || path == "/") || components.percentEncodedQuery != nil
            || components.percentEncodedFragment != nil {
            return .failure(.notAnOrigin)
        }

        // `URLComponents` accepts any digit string as a port and treats a
        // bare `:` as no port, so `:65536`, `:0` or `host:` would otherwise
        // be saved and opened. An explicit port must be 1-65535 digits.
        if let portText = explicitPort(in: authority(of: candidate)) {
            guard !portText.isEmpty, portText.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let port = Int(portText), validPorts.contains(port),
                  components.port == port else {
                return .failure(.malformed)
            }
        }

        let host = rawHost.lowercased()
        var normalized = URLComponents()
        normalized.scheme = "https"
        normalized.host = host
        normalized.port = components.port
        guard let url = normalized.url else { return .failure(.malformed) }
        // The saved value must pass this same check at the next launch, so
        // the limit also applies after `https://` is added or the host is
        // encoded.
        if url.absoluteString.utf8.count > maxBytes { return .failure(.tooLong) }
        return .success(ServerOrigin(url: url, host: host))
    }

    /// Rejects malformed IP literals, which `URLComponents` accepts as
    /// ordinary hosts but Safari refuses (as the WHATWG URL parser does).
    /// - A bracketed host must be a valid IPv6 address, and an IPv6 address
    ///   must be bracketed;
    ///   `bracketed` comes from the authority text, so it holds even if the
    ///   parsed host lost its brackets.
    /// - A host whose last label is numeric (or `0x` + hex digits) is an IPv4 literal and
    ///   must be a dotted quad of 0-255; shorthand such as `127.1` or `0x7f.1`
    ///   is refused.
    /// Other hosts are names and are left to DNS.
    static func hostIsUsable(_ rawHost: String, bracketed: Bool) -> Bool {
        var host = rawHost
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        // Brackets are only for IPv6 in Safari (no IPvFuture such as
        // `[v1.example]`), so every bracketed host takes the IPv6 check.
        if host.contains("[") || host.contains("]") { return false }
        // An IPv6 address must be written in literal brackets. Colons that
        // arrive without them (decoded from `%3A`) are refused.
        if host.contains(":") && !bracketed { return false }
        if bracketed {
            var address = in6_addr()
            return inet_pton(AF_INET6, host, &address) == 1
        }
        // Judge the name as the browser will see it. IDNA (UTS #46) maps
        // compatibility forms, so fullwidth `．１２３` becomes `.123`, and
        // treats the ideographic full stops as dots.
        host = host.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "\u{3002}", with: ".")
            .replacingOccurrences(of: "\u{FF61}", with: ".")
        // `URLComponents.host` is percent-decoded, so `chat%2Fexample.com`
        // arrives with a `/`, and IDNA silently drops format characters such
        // as the soft hyphen, so `127.%C2%AD1` would become `127.1`. Rather
        // than model every IDNA rule, allow only what a name is made of.
        if !host.unicodeScalars.allSatisfy(isAllowedInName) { return false }
        let name = host.hasSuffix(".") ? host.dropLast() : host[...]
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard let last = labels.last, !labels.contains(where: { $0.isEmpty }) else { return false }
        // An IPv4 part is decimal digits, or `0x` and hex digits (possibly
        // none), as in the WHATWG parser; `0xlab` is an ordinary name.
        let lower = last.lowercased()
        let numeric = !last.isEmpty && (last.allSatisfy { $0.isASCII && $0.isNumber }
            || (lower.hasPrefix("0x") && lower.dropFirst(2).allSatisfy { $0.isASCII && $0.isHexDigit }))
        // An `xn--` label must decode as Punycode to a valid non-ASCII
        // label, or Safari's IDNA step refuses the host (`xn--a.example`).
        for label in labels where label.lowercased().hasPrefix("xn--") {
            if !isValidACELabel(label.lowercased()) { return false }
        }
        guard numeric else { return true }
        // WHATWG ignores one trailing dot on an IPv4 host (`192.168.0.10.`).
        let quad = host.hasSuffix(".") ? String(host.dropLast()) : host
        var address = in_addr()
        return inet_pton(AF_INET, quad, &address) == 1
    }

    /// UTS #46 check of an `xn--` label: the rest must decode as Punycode
    /// (RFC 3492) to a non-empty, NFC, not-all-ASCII label whose characters
    /// are allowed in a name.
    static func isValidACELabel(_ label: String) -> Bool {
        guard let decoded = punycodeDecode(String(label.dropFirst(4))), !decoded.isEmpty else { return false }
        let text = String(String.UnicodeScalarView(decoded))
        return !decoded.allSatisfy(\.isASCII)
            && text.precomposedStringWithCanonicalMapping.unicodeScalars.elementsEqual(decoded)
            && decoded.allSatisfy(isAllowedInName)
    }

    /// RFC 3492 Punycode decoding; nil for any malformed input.
    static func punycodeDecode(_ input: String) -> [Unicode.Scalar]? {
        let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700
        guard input.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        var output: [Unicode.Scalar] = []
        var rest = Substring(input)
        if let dash = input.lastIndex(of: "-") {
            output = input[..<dash].unicodeScalars.map { $0 }
            rest = input[input.index(after: dash)...]
        }
        func adapt(_ delta: Int, _ count: Int, _ first: Bool) -> Int {
            var delta = first ? delta / damp : delta / 2
            delta += delta / count
            var k = 0
            while delta > ((base - tMin) * tMax) / 2 {
                delta /= base - tMin
                k += base
            }
            return k + (base - tMin + 1) * delta / (delta + skew)
        }
        var n = 0x80, i = 0, bias = 72
        var digits = rest.unicodeScalars.makeIterator()
        var next = digits.next()
        while next != nil {
            let oldI = i
            var w = 1
            var k = base
            while true {
                guard let c = next else { return nil }
                next = digits.next()
                let digit: Int
                switch c.value {
                case 0x61...0x7A: digit = Int(c.value) - 0x61
                case 0x41...0x5A: digit = Int(c.value) - 0x41
                case 0x30...0x39: digit = Int(c.value) - 0x30 + 26
                default: return nil
                }
                let (dw, o1) = digit.multipliedReportingOverflow(by: w)
                let (sum, o2) = i.addingReportingOverflow(dw)
                guard !o1, !o2 else { return nil }
                i = sum
                let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                if digit < t { break }
                let (nw, o3) = w.multipliedReportingOverflow(by: base - t)
                guard !o3 else { return nil }
                w = nw
                k += base
            }
            let count = output.count + 1
            bias = adapt(i - oldI, count, oldI == 0)
            let (nn, o4) = n.addingReportingOverflow(i / count)
            guard !o4, let scalar = Unicode.Scalar(UInt32(clamping: nn)), nn <= 0x10FFFF else { return nil }
            n = nn
            i %= count
            output.insert(scalar, at: i)
            i += 1
        }
        return output
    }

    /// ASCII letters, digits, `-`, `_` and `.`, and non-ASCII letters, marks
    /// and numbers (internationalized names). Everything else, including
    /// controls, spaces, URL delimiters, `%` and format or ignorable
    /// characters such as U+00AD or U+200B, is refused.
    private static func isAllowedInName(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.isASCII {
            return asciiNameCharacters.contains(scalar)
        }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark,
             .decimalNumber, .letterNumber, .otherNumber:
            return !scalar.properties.isDefaultIgnorableCodePoint
        default:
            return false
        }
    }

    private static let asciiNameCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")

    /// The text after the port colon, or nil when the authority has no
    /// explicit port. A bracketed IPv6 host's own colons are skipped.
    private static func explicitPort(in authority: Substring) -> Substring? {
        let hostEnd = authority.lastIndex(of: "]") ?? authority.startIndex
        guard let colon = authority[hostEnd...].lastIndex(of: ":") else { return nil }
        return authority[authority.index(after: colon)...]
    }

    /// The text between `://` and the first `/`, `?` or `#`.
    private static func authority(of candidate: String) -> Substring {
        guard let start = candidate.range(of: "://")?.upperBound else { return "" }
        let rest = candidate[start...]
        let end = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? rest.endIndex
        return rest[..<end]
    }
}

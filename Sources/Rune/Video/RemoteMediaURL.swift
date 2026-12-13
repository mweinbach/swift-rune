import Foundation

public let MAX_REDIRECTS_CAP = 16
public let DEFAULT_MAX_URL_BYTES = 8 * 1024

public enum UrlScheme: String, Sendable {
    case http, https
    public var defaultPort: UInt16 { self == .https ? 443 : 80 }
}

/// Policy applied before dispatch and again at every redirect. A fetcher that
/// performs DNS resolution must check the resolved peer with validateIP too.
public struct UrlPolicy: Sendable, Equatable {
    public var allowHTTP = true
    public var allowPrivateHosts = false
    public var allowHTTPSDowngrade = false
    public var maxRedirects = 5
    public var maxURLBytes = DEFAULT_MAX_URL_BYTES
    public var stripCredentialsOnCrossOrigin = true
    public var allowedHosts: Set<String> = []

    public init() {}
    public static func strict() -> Self { Self() }
    public static var httpsOnly: Self { var policy = Self(); policy.allowHTTP = false; return policy }
    public static var allowLocalDev: Self { var policy = Self(); policy.allowPrivateHosts = true; return policy }
    public var effectiveMaxRedirects: Int { min(MAX_REDIRECTS_CAP, max(0, maxRedirects)) }

    public func withAllowedHosts<S: Sequence>(_ hosts: S) -> Self where S.Element == String {
        var copy = self
        copy.allowedHosts = Set(hosts.map(Self.normalized).filter { !$0.isEmpty })
        return copy
    }

    fileprivate static func normalized(_ input: String) -> String {
        var host = trimmedMediaField(input).lowercased()
        while host.last == "." { host.removeLast() }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        return host
    }

    public func validateIP(_ address: String) throws {
        let host = Self.normalized(address)
        let ip = try RemoteIPAddress(host)
        if !allowPrivateHosts && ip.blocked { throw RemoteError.blockedHost }
    }

    public func validateHost(_ input: String) throws {
        let host = Self.normalized(input)
        guard !host.isEmpty, !host.contains("%") else { throw RemoteError.invalidURL }
        guard allowedHosts.isEmpty || allowedHosts.contains(where: { Self.normalized($0) == host }) else {
            throw RemoteError.blockedHost
        }
        if host.contains(":") { return try validateIP(host) }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253,
              labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-"
                  && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }) else {
            throw RemoteError.invalidURL
        }
        let numeric = labels.allSatisfy { label in
            if label.hasPrefix("0x") { return label.count > 2 && label.dropFirst(2).allSatisfy(\.isHexDigit) }
            return label.allSatisfy(\.isNumber)
        }
        if numeric {
            guard let literal = try? RemoteIPAddress(host) else { throw RemoteError.blockedHost }
            if literal.blocked && !allowPrivateHosts { throw RemoteError.blockedHost }
        }
        if !allowPrivateHosts && (["localhost", "instance-data", "metadata.goog"].contains(host)
            || [".internal", ".localhost", ".local"].contains(where: host.hasSuffix)) {
            throw RemoteError.blockedHost
        }
    }

    internal func validate(_ raw: String, relativeTo base: URL? = nil) throws -> URL {
        if let base {
            var redirects = RedirectGuard(try ValidatedUrl.parse(base.absoluteString, policy: self))
            return try redirects.step(raw, policy: self).nextURL.url
        }
        return try ValidatedUrl.parse(raw, policy: self).url
    }
}

/// A syntactically checked HTTP(S) URL with a normalized host and origin.
public struct ValidatedUrl: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    public let scheme: UrlScheme
    public let host: String
    public let port: UInt16?
    public let pathAndQuery: String
    public let url: URL
    public var effectivePort: UInt16 { port ?? scheme.defaultPort }
    public var path: String { String(decoding: pathAndQuery.utf8.prefix { $0 != 0x3F }, as: UTF8.self) }
    public var asString: String { origin + pathAndQuery }
    public var description: String { asString }
    public var debugDescription: String { "ValidatedUrl(\(origin))" }

    private static func origin(_ scheme: UrlScheme, _ host: String, _ port: UInt16?) -> String {
        var text = scheme.rawValue + "://" + (host.contains(":") ? "[\(host)]" : host)
        if let port, port != scheme.defaultPort { text += ":\(port)" }
        return text
    }
    private var origin: String { Self.origin(scheme, host, port) }

    public static func parse(_ raw: String, policy: UrlPolicy = .strict()) throws -> Self {
        // URI separators are ASCII bytes. A combining mark in a path or query must
        // never make its preceding slash, question mark or fragment marker disappear.
        let rawBytes = raw.utf8
        guard !rawBytes.isEmpty, rawBytes.count <= policy.maxURLBytes,
              rawBytes.allSatisfy({ $0 > 32 && $0 != 127 && $0 != 0x5C }) else { throw RemoteError.invalidURL }
        let value = rawBytes.prefix { $0 != 0x23 }
        guard let separator = value.firstIndex(of: 0x3A), value[separator...].starts(with: "://".utf8),
              let scheme = UrlScheme(rawValue: String(decoding: value[..<separator], as: UTF8.self).lowercased()),
              scheme == .https || policy.allowHTTP else { throw RemoteError.invalidURL }
        let remainder = value[separator...].dropFirst(3)
        let authorityBytes = remainder.prefix { $0 != 0x2F && $0 != 0x3F }
        let authority = String(decoding: authorityBytes, as: UTF8.self)
        guard !authority.isEmpty, !authority.contains("@") else { throw RemoteError.invalidURL }
        let host: String
        let portText: Substring
        if authority.first == "[" {
            guard let close = authority.firstIndex(of: "]") else { throw RemoteError.invalidURL }
            let literal = String(authority[..<close].dropFirst())
            guard literal.contains(":") else { throw RemoteError.invalidURL }
            host = try RemoteIPAddress(literal).canonical
            portText = authority[authority.index(after: close)...]
        } else {
            let name = authority.prefix { $0 != ":" }
            guard name.allSatisfy({
                $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_")
            }) else { throw RemoteError.invalidURL }
            // Trailing DNS dots are ignored for host policy but distinguish origins.
            host = name.lowercased()
            portText = authority[name.endIndex...]
        }
        let port: UInt16?
        if portText.isEmpty {
            port = nil
        } else {
            guard portText.first == ":", portText.dropFirst().utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = UInt16(portText.dropFirst()), number > 0 else { throw RemoteError.invalidURL }
            port = number
        }
        try policy.validateHost(host)
        let suffix = remainder[authorityBytes.endIndex...]
        let path = (suffix.first == 0x2F ? "" : "/") + String(decoding: suffix, as: UTF8.self)
        let canonical = origin(scheme, host, port) + path
        guard let url = URL(string: canonical), url.host != nil, url.user == nil, url.password == nil,
              url.absoluteString.utf8.count <= policy.maxURLBytes else { throw RemoteError.invalidURL }
        return Self(scheme: scheme, host: host, port: port, pathAndQuery: path, url: url)
    }

    public func isSameOrigin(_ other: Self) -> Bool {
        scheme == other.scheme && host == other.host && effectivePort == other.effectivePort
    }

    public func resolveRedirect(_ location: String, policy: UrlPolicy = .strict()) throws -> Self {
        let loc = String(trimmedMediaField(location))
        guard !loc.isEmpty, loc.utf8.count <= policy.maxURLBytes,
              loc.utf8.allSatisfy({ $0 > 32 && $0 != 127 }) else { throw RemoteError.redirectRejected }
        let resolved: String
        if loc.contains("://") { resolved = loc }
        else if loc.utf8.starts(with: "//".utf8) { resolved = scheme.rawValue + ":" + loc }
        else if loc.utf8.first == 0x2F { resolved = origin + loc }
        else if loc.utf8.first == 0x3F { resolved = origin + path + loc }
        else {
            // Keep the exact spelling of a relative reference for request identity.
            // The URL transport performs any required percent encoding.
            let base = path.utf8
            guard let slash = base.lastIndex(of: 0x2F) else { throw RemoteError.redirectRejected }
            resolved = origin + String(decoding: base[...slash], as: UTF8.self) + loc
        }
        do { return try Self.parse(resolved, policy: policy) }
        catch RemoteError.blockedHost { throw RemoteError.blockedHost }
        catch { throw RemoteError.redirectRejected }
    }
}

public typealias ValidatedURL = ValidatedUrl

public struct RedirectStep: Sendable, Equatable {
    public let nextURL: ValidatedUrl
    public let crossOrigin: Bool
    public let stripCredentials: Bool
    public let hop: Int
}

public struct RedirectGuard: Sendable {
    public private(set) var current: ValidatedUrl
    public private(set) var hops = 0
    private var visited: Set<[UInt8]>

    public init(_ initial: ValidatedUrl) {
        current = initial
        visited = [Array(initial.asString.utf8)]
    }

    public mutating func step(_ location: String, policy: UrlPolicy = .strict()) throws -> RedirectStep {
        guard hops < policy.effectiveMaxRedirects else { throw RemoteError.redirectRejected }
        let next = try current.resolveRedirect(location, policy: policy)
        guard policy.allowHTTPSDowngrade || current.scheme != .https || next.scheme != .http,
              visited.insert(Array(next.asString.utf8)).inserted else { throw RemoteError.redirectRejected }
        let crossOrigin = !current.isSameOrigin(next)
        current = next
        hops += 1
        return RedirectStep(nextURL: next, crossOrigin: crossOrigin,
                            stripCredentials: crossOrigin && policy.stripCredentialsOnCrossOrigin, hop: hops)
    }
}

extension ValidatedUrl {
    /// Strict literal syntax shared with the inline-code HTTP(S) scanner.
    /// Validating the spelling alone does not authorize a network request.
    package static func isIPv6Literal(_ host: String) -> Bool {
        if case .v6? = try? RemoteIPAddress(host) { return true }
        return false
    }
}

/// Parsing is independent of libc's permissive numeric host spellings. In
/// particular octal IPv4 and IPv6 zone identifiers cannot change the peer.
private enum RemoteIPAddress {
    case v4([UInt8])
    case v6([UInt16])

    init(_ host: String) throws {
        guard host.utf8.count <= 45, !host.isEmpty, !host.contains("%") else { throw RemoteError.invalidURL }
        if !host.contains(":") {
            self = .v4(try Self.ipv4(host))
            return
        }
        let pieces = host.components(separatedBy: "::")
        guard pieces.count == 1 || pieces.count == 2 else { throw RemoteError.invalidURL }
        func words(_ text: String, last: Bool) throws -> [UInt16] {
            if text.isEmpty { return [] }
            let fields = text.split(separator: ":", omittingEmptySubsequences: false)
            var result: [UInt16] = []
            for (i, field) in fields.enumerated() {
                if last && i == fields.count - 1 && field.contains(".") {
                    let bytes = try Self.ipv4(String(field))
                    result.append(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
                    result.append(UInt16(bytes[2]) << 8 | UInt16(bytes[3]))
                } else {
                    guard (1...4).contains(field.count), field.allSatisfy({ $0.isASCII && $0.isHexDigit }),
                          let value = UInt16(field, radix: 16) else { throw RemoteError.invalidURL }
                    result.append(value)
                }
            }
            return result
        }
        let left = try words(pieces[0], last: pieces.count == 1)
        let right = pieces.count == 2 ? try words(pieces[1], last: true) : []
        let missing = 8 - left.count - right.count
        guard pieces.count == 2 ? missing > 0 : missing == 0 else { throw RemoteError.invalidURL }
        self = .v6(left + [UInt16](repeating: 0, count: missing) + right)
    }

    private static func ipv4(_ text: String) throws -> [UInt8] {
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        let bytes = fields.compactMap { UInt8($0) }
        guard fields.count == 4, bytes.count == 4, bytes.map(String.init).joined(separator: ".") == text else {
            throw RemoteError.invalidURL
        }
        return bytes
    }

    private static func embedded(_ hi: UInt16, _ lo: UInt16) -> [UInt8] {
        [UInt8(hi >> 8), UInt8(truncatingIfNeeded: hi), UInt8(lo >> 8), UInt8(truncatingIfNeeded: lo)]
    }

    var canonical: String {
        switch self {
        case .v4(let v): return v.map(String.init).joined(separator: ".")
        case .v6(let v):
            if v.prefix(5).allSatisfy({ $0 == 0 }), v[5] == 0xffff {
                return "::ffff:" + Self.v4(Self.embedded(v[6], v[7])).canonical
            }
            var start = 0, count = 0
            var i = 0
            while i < v.count {
                if v[i] != 0 { i += 1; continue }
                let begin = i
                while i < v.count && v[i] == 0 { i += 1 }
                if i - begin > count { start = begin; count = i - begin }
            }
            let words = v.map { String($0, radix: 16) }
            if count < 2 { return words.joined(separator: ":") }
            return words.prefix(start).joined(separator: ":") + "::" + words.dropFirst(start + count).joined(separator: ":")
        }
    }

    var blocked: Bool {
        switch self {
        case .v4(let v):
            let (a, b, c) = (v[0], v[1], v[2])
            return a == 0 || a == 10 || a == 127 || a >= 224 || a == 100 && (64...127).contains(b)
                || a == 169 && b == 254 || a == 172 && (16...31).contains(b)
                || a == 192 && (b == 168 || b == 0) || a == 198 && (b == 18 || b == 19 || b == 51 && c == 100)
                || a == 203 && b == 0 && c == 113
        case .v6(let v):
            let mapped = v.prefix(5).allSatisfy { $0 == 0 } && (v[5] == 0xffff || v[5] == 0)
            let nat64 = v[0] == 0x64 && v[1] == 0xff9b && v[2...5].allSatisfy { $0 == 0 }
            if mapped || nat64 { return Self.v4(Self.embedded(v[6], v[7])).blocked }
            if v[0] == 0x2002 { return Self.v4(Self.embedded(v[1], v[2])).blocked }
            return v[0] & 0xff00 == 0xff00 || v[0] & 0xfe00 == 0xfc00 || v[0] & 0xffc0 == 0xfe80 ||
                v[0] & 0xffc0 == 0xfec0 || v[0] == 0x2001 && (v[1] == 0 || v[1] == 0x0db8)
        }
    }
}

// rune-image/src/lottie/url.rs
import Foundation

enum LottieUrlTarget: Equatable {
    case localFile(String)
    case remoteUrl(String)
}

/// Validate the exact spelling sent to a loader. Only canonicalized URLs become
/// cache keys. No DNS, implicit percent decoding or network access is involved.
public struct LottieUrlPolicy: Sendable, Hashable {
    #if os(WASI)
    public var allowFile = false
    #else
    public var allowFile = true
    #endif
    public var allowHttp = false
    public var allowPrivateHosts = false
    public var allowRelative = true
    public var maxUrlBytes = 4 * 1024
    public var allowedHosts: [String] = []

    public init() {}
    public static func strict() -> Self { Self() }
    public static func httpsOnly() -> Self { Self().withAllowFile(false).withAllowRelative(false) }
    public static func allowLocalDev() -> Self { Self().withAllowHttp(true).withAllowPrivateHosts(true) }
    public consuming func withAllowHttp(_ allow: Bool) -> Self { allowHttp = allow; return self }
    public consuming func withAllowFile(_ allow: Bool) -> Self { allowFile = allow; return self }
    public consuming func withAllowPrivateHosts(_ allow: Bool) -> Self { allowPrivateHosts = allow; return self }
    public consuming func withAllowRelative(_ allow: Bool) -> Self { allowRelative = allow; return self }
    public consuming func withMaxUrlBytes(_ value: Int) -> Self { maxUrlBytes = value; return self }
    public consuming func withAllowedHosts<S: Sequence>(_ hosts: S) -> Self where S.Element == String {
        allowedHosts = hosts.compactMap { raw in
            var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.hasPrefix("["), name.hasSuffix("]") {
                return LottieHost.ipv6(String(name.dropFirst().dropLast()))?.name
            }
            if let host = LottieHost.ipv6(name) { return host.name }
            while name.last == "." { name.removeLast() }
            return name.isEmpty ? nil : name.lowercased()
        }
        return self
    }

    func validate(_ url: String) throws -> LottieUrlTarget {
        guard !url.isEmpty else { throw LottieError.urlRejected("URL is empty") }
        guard url.utf8.count <= maxUrlBytes else {
            throw LottieError.urlRejected("URL length (\(url.utf8.count) bytes) exceeds limit (\(maxUrlBytes))")
        }
        guard url == url.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw LottieError.urlRejected("leading or trailing whitespace is disallowed in URLs")
        }
        guard !url.utf8.contains(where: { $0 < 32 || $0 == 127 }) else {
            throw LottieError.urlRejected("URL contains forbidden control characters")
        }
        if let colon = url.firstIndex(of: ":") {
            let prefix = url[..<colon]
            if prefix.count > 1, prefix.first?.isLetter == true,
               prefix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) {
                let scheme = prefix.lowercased()
                switch scheme {
                case "file": return try local(url, fileUrl: true)
                case "http" where !allowHttp: throw LottieError.urlRejected("cleartext http:// URLs are disallowed by LottieUrlPolicy")
                case "https", "http": return try remote(scheme, url[url.index(after: colon)...])
                default: throw LottieError.urlRejected("disallowed URL scheme `\(prefix)`")
                }
            }
        }
        return try local(url, fileUrl: false)
    }

    private func local(_ url: String, fileUrl: Bool) throws -> LottieUrlTarget {
        if !fileUrl {
            guard !ImageCache.isUNCOrDevicePath(url), !Self.traversal(url) else {
                throw LottieError.urlRejected("unsafe local path: \(url)")
            }
            let bytes = Array(url.utf8.prefix(2))
            let drive = bytes.count == 2 && bytes[1] == 58 && url.first?.isASCII == true && url.first?.isLetter == true
            let absolute = url.hasPrefix("/") || url.hasPrefix("\\") || drive
            if !absolute {
                guard allowRelative else { throw LottieError.urlRejected("relative URLs are disallowed by LottieUrlPolicy") }
                let first = url.utf8.prefix { ![47, 92, 63, 35].contains($0) }
                guard !first.contains(58) else { throw LottieError.urlRejected("ambiguous scheme-like prefix in relative URL") }
            }
            #if os(WASI)
            guard !absolute, !url.utf8.contains(92), !url.utf8.contains(32) else {
                throw LottieError.urlRejected("unsupported relative URL on web")
            }
            return .remoteUrl(url)
            #endif
        }
        #if os(WASI)
        throw LottieError.urlRejected("file:// URLs are unsupported on web")
        #else
        guard allowFile else { throw LottieError.urlRejected("local file paths are disallowed by LottieUrlPolicy") }
        switch ImageCache.filePath(for: url) {
        case .failure(let e): throw LottieError.urlRejected(e.message)
        case .success(let path):
            guard !path.utf8.contains(0), !Self.traversal(path), !ImageCache.isUNCOrDevicePath(path) else {
                throw LottieError.urlRejected("unsafe path in file:// URL: \(url)")
            }
            return .localFile(path)
        }
        #endif
    }

    private static func traversal(_ path: String) -> Bool {
        let base = path.utf8.prefix { $0 != 63 && $0 != 35 }
        func parent(_ bytes: [UInt8]) -> Bool {
            bytes.split { $0 == 47 || $0 == 92 }.contains { $0.elementsEqual([46, 46]) }
        }
        if parent(Array(base)) { return true }
        guard base.contains(37) else { return false }
        var iter = base.makeIterator(), decoded: [UInt8] = []
        while let b = iter.next() {
            guard b == 37 else { decoded.append(b); continue }
            guard let a = iter.next(), let b = iter.next(),
                  let hi = asciiHex(a), let lo = asciiHex(b), hi != 0 || lo != 0 else { return true }
            decoded.append(hi << 4 | lo)
        }
        return parent(decoded)
    }

    private func remote(_ scheme: String, _ rest: Substring) throws -> LottieUrlTarget {
        guard rest.hasPrefix("//") else { throw LottieError.urlRejected("remote URL missing `//` authority prefix") }
        let raw = rest.dropFirst(2).utf8
        guard !raw.contains(32) else { throw LottieError.urlRejected("whitespace is disallowed in remote URLs") }
        let authority = raw.prefix { ![47, 63, 35, 92].contains($0) }
        guard !authority.isEmpty, authority.allSatisfy({ $0 < 128 && $0 != 64 && $0 != 37 }) else {
            throw LottieError.urlRejected("missing host, userinfo, percent-encoding or non-ASCII in URL authority")
        }
        let tail = raw.dropFirst(authority.count)
        let path = tail.prefix { $0 != 63 && $0 != 35 }
        guard !path.contains(92), !Self.traversal(String(decoding: path, as: UTF8.self)) else {
            throw LottieError.urlRejected("unsafe path in remote URL")
        }
        let (host, port) = try LottieHost.parse(String(decoding: authority, as: UTF8.self))
        if !allowedHosts.isEmpty, !allowedHosts.contains(host.name) {
            throw LottieError.urlRejected("host `\(host.name)` is not in LottieUrlPolicy::allowed_hosts")
        }
        if !allowPrivateHosts, host.isPrivate {
            throw LottieError.urlRejected("private, loopback, or metadata host `\(host.name)` is blocked by SSRF policy")
        }
        var result = scheme + "://" + (host.name.contains(":") ? "[\(host.name)]" : host.name)
        if let port, port != (scheme == "https" ? 443 : 80) { result += ":\(port)" }
        if path.isEmpty { result += "/" }
        result += String(decoding: tail, as: UTF8.self)
        return .remoteUrl(result)
    }
}

private func asciiHex(_ byte: UInt8) -> UInt8? {
    switch byte {
    case 48...57: byte - 48
    case 65...70: byte - 55
    case 97...102: byte - 87
    default: nil
    }
}

/// A byte-oriented parser keeps native and WebAssembly policy decisions identical.
/// Accept only dotted-decimal IPv4. Loose parsers also interpret octal, hex and
/// shortened hosts as IPv4, potentially bypassing private address checks.
private struct LottieHost {
    var name: String
    var isPrivate: Bool

    static func parse(_ authority: String) throws -> (Self, UInt16?) {
        func port(_ input: Substring) throws -> UInt16 {
            guard input.utf8.allSatisfy({ (48...57).contains($0) }), let n = UInt16(input), n > 0 else {
                throw LottieError.urlRejected("invalid URL port `\(input)`")
            }
            return n
        }
        if authority.hasPrefix("[") {
            guard let end = authority.firstIndex(of: "]"), let host = ipv6(String(authority[..<end].dropFirst())) else {
                throw LottieError.urlRejected("invalid IPv6 literal")
            }
            let suffix = authority[authority.index(after: end)...]
            if suffix.isEmpty { return (host, nil) }
            guard suffix.first == ":" else { throw LottieError.urlRejected("unexpected characters after IPv6 host literal") }
            return try (host, port(suffix.dropFirst()))
        }
        var host = authority.lowercased()
        var value: UInt16?
        if let colon = host.lastIndex(of: ":") {
            value = try port(host[host.index(after: colon)...])
            host.removeSubrange(colon...)
        }
        guard !host.isEmpty, !host.hasPrefix("."), !host.contains(".."),
              host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else {
            throw LottieError.urlRejected("invalid host `\(host)`")
        }
        if host.last == "." { host.removeLast() }
        if let octets = ipv4(host) { return (Self(name: host, isPrivate: private4(octets)), value) }
        let labels = host.split(separator: ".")
        let decimal = labels.allSatisfy { $0.allSatisfy(\.isNumber) }
        if decimal || (labels.count <= 4 && labels.allSatisfy({ label in
            label.allSatisfy(\.isNumber) || (label.hasPrefix("0x") && label.count > 2 && label.dropFirst(2).allSatisfy(\.isHexDigit))
        })) { throw LottieError.urlRejected("ambiguous numeric IPv4 host `\(host)` is disallowed") }
        let local = host == "localhost" || [".localhost", ".local", ".internal", ".home.arpa"].contains { host.hasSuffix($0) }
        return (Self(name: host, isPrivate: local), value)
    }

    static func ipv4(_ s: String) -> [UInt8]? {
        let labels = s.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 4 else { return nil }
        var bytes: [UInt8] = []
        for label in labels {
            guard !label.isEmpty, label.count == 1 || label.first != "0",
                  label.utf8.allSatisfy({ (48...57).contains($0) }), let n = UInt8(label) else { return nil }
            bytes.append(n)
        }
        return bytes
    }

    static func private4(_ ip: [UInt8]) -> Bool {
        let a = ip[0], b = ip[1], c = ip[2]
        return a == 0 || a == 10 || a == 127 || a >= 224 ||
            (a == 100 && b & 0xc0 == 64) || (a == 169 && b == 254) ||
            (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) ||
            (a == 192 && b == 0 && c == 2) || (a == 198 && b == 51 && c == 100) ||
            (a == 203 && b == 0 && c == 113) || (a == 198 && b & 0xfe == 18)
    }

    static func ipv6(_ literal: String) -> Self? {
        guard literal.contains(":"), literal.utf8.count <= 45 else { return nil }
        var input = literal
        if input.contains(".") {
            guard let colon = input.lastIndex(of: ":"), let v4 = ipv4(String(input[input.index(after: colon)...])) else { return nil }
            let high = UInt16(v4[0]) << 8 | UInt16(v4[1]), low = UInt16(v4[2]) << 8 | UInt16(v4[3])
            input = String(input[...colon]) + String(high, radix: 16) + ":" + String(low, radix: 16)
        }
        func words(_ side: String) -> [UInt16]? {
            guard !side.isEmpty else { return [] }
            var values: [UInt16] = []
            for field in side.split(separator: ":", omittingEmptySubsequences: false) {
                guard (1...4).contains(field.utf8.count), field.utf8.allSatisfy({ asciiHex($0) != nil }),
                      let word = UInt16(field, radix: 16) else { return nil }
                values.append(word)
            }
            return values
        }
        let halves = input.components(separatedBy: "::")
        guard halves.count <= 2, var groups = words(halves[0]) else { return nil }
        if halves.count == 2 {
            guard let suffix = words(halves[1]), groups.count + suffix.count < 8 else { return nil }
            groups += Array(repeating: 0, count: 8 - groups.count - suffix.count)
            groups += suffix
        }
        guard groups.count == 8 else { return nil }
        return Self(name: format6(groups), isPrivate: private6(groups))
    }

    static func octets(_ a: UInt16, _ b: UInt16) -> [UInt8] {
        [UInt8(a >> 8), UInt8(a & 255), UInt8(b >> 8), UInt8(b & 255)]
    }

    static func format6(_ words: [UInt16]) -> String {
        if words.prefix(6).elementsEqual([0, 0, 0, 0, 0, 0xffff]) {
            return "::ffff:" + octets(words[6], words[7]).map(String.init).joined(separator: ".")
        }
        var best = 0..<0, i = 0
        while i < words.count {
            if words[i] != 0 { i += 1; continue }
            let start = i
            while i < words.count, words[i] == 0 { i += 1 }
            if i - start > best.count { best = start..<i }
        }
        let hex = words.map { String($0, radix: 16) }
        if best.count < 2 { return hex.joined(separator: ":") }
        return hex[..<best.lowerBound].joined(separator: ":") + "::" + hex[best.upperBound...].joined(separator: ":")
    }

    static func private6(_ s: [UInt16]) -> Bool {
        let a = s[0], b = s[1]
        if s.prefix(6).elementsEqual([0, 0, 0, 0, 0, 0xffff]) || s.prefix(6).allSatisfy({ $0 == 0 }) ||
            s.prefix(6).elementsEqual([0, 0, 0, 0, 0xffff, 0]) || s.prefix(6).elementsEqual([0x64, 0xff9b, 0, 0, 0, 0]) {
            return private4(octets(s[6], s[7]))
        }
        if a == 0x2002 { return private4(octets(b, s[2])) }
        return a & 0xff00 == 0xff00 || a & 0xfe00 == 0xfc00 || a & 0xffc0 == 0xfe80 || a & 0xffc0 == 0xfec0 ||
            s.prefix(3).elementsEqual([0x64, 0xff9b, 1]) || s.prefix(4).elementsEqual([0x100, 0, 0, 0]) ||
            (a == 0x2001 && (b == 0 || (b == 2 && s[2] == 0) || b & 0xfff0 == 0x10 || b & 0xfff0 == 0x20 || b == 0xdb8))
    }
}

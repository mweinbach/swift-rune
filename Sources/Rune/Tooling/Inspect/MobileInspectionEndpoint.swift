/// Accepted by an opt-in developer build on a mobile device. The two TCP
/// variants encode the host in the type so binding never involves DNS.
package enum MobileInspectionEndpoint: Hashable, Sendable {
    case tcp(ipv6: Bool, port: UInt16)
    case abstract(String)

    package struct Invalid: Error, CustomStringConvertible {
        package let description: String
        init(_ description: String) { self.description = description }
    }

    package init(_ raw: String) throws(Invalid) {
        guard !raw.isEmpty else { throw Invalid("inspect socket endpoint must not be empty") }
        guard !raw.utf8.contains(0) else { throw Invalid("inspect socket endpoint must not contain NUL bytes") }
        guard !raw.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw Invalid("inspect socket endpoint must not contain control characters")
        }
        guard raw.first?.isWhitespace == false, raw.last?.isWhitespace == false else {
            throw Invalid("inspect socket endpoint must not have leading or trailing whitespace")
        }
        if raw.hasPrefix("localabstract:") {
            let name = raw.dropFirst("localabstract:".count)
            guard (1...106).contains(name.utf8.count) else {
                throw Invalid("localabstract: inspect socket name must contain 1 to 106 bytes")
            }
            guard name.utf8.allSatisfy({ byte in
                switch byte {
                case 48...57, 65...90, 97...122, 46, 95, 58, 45: return true
                default: return false
                }
            }) else {
                throw Invalid("localabstract: names allow ASCII letters, digits, '.', '_', ':', and '-' only")
            }
            self = .abstract(String(name))
            return
        }
        let address = raw.hasPrefix("tcp://") ? raw.dropFirst(6) : raw[...]
        let ipv6 = address.hasPrefix("[::1]:")
        guard ipv6 || address.hasPrefix("127.0.0.1:") else {
            throw Invalid("inspect socket requires strict loopback (127.0.0.1:<port> or [::1]:<port>) or localabstract:<name>")
        }
        let digits = address.dropFirst(ipv6 ? 6 : 10)
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }), let port = UInt16(digits) else {
            throw Invalid("inspect socket port must be a decimal integer between 0 and 65535")
        }
        self = .tcp(ipv6: ipv6, port: port)
    }

    static func resolve(devTooling: Bool, explicit: String?, intentExtra: String?, environment: String?) throws(Invalid) -> Self? {
        let fallback = [intentExtra, environment].compactMap { $0 }.first { !$0.isEmpty }
        guard let raw = explicit ?? fallback else { return nil }
        guard devTooling else { throw Invalid("--inspect-socket requires Rune developer tooling") }
        return try Self(raw)
    }

    var transport: String {
        switch self {
        case .tcp: "tcp-loopback"
        case .abstract: "unix-abstract"
        }
    }

    var display: String {
        switch self {
        case .tcp(let ipv6, let port): "tcp://\(ipv6 ? "[::1]" : "127.0.0.1"):\(port)"
        case .abstract(let name): "localabstract:\(name)"
        }
    }
}

#if canImport(CRuneProcwatch)
import CRuneProcwatch
#endif

/// An OTLP destination with no nonlocal address representation.
package struct LocalTraceTarget: Equatable, Sendable {
    private let ipv4Tail: UInt32?
    package let port: UInt16
    package var host: String {
        guard let part = ipv4Tail else { return "::1" }
        return "127.\(part >> 16).\((part >> 8) & 255).\(part & 255)"
    }

    package init?(authority: Substring) {
        guard let colon = authority.lastIndex(of: ":") else { return nil }
        let number = authority[authority.index(after: colon)...]
        guard number.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let port = UInt16(number) else { return nil }
        self.port = port
        let name = authority[..<colon]
        if name == "localhost" {
            ipv4Tail = 1
        } else if name.first == "[", name.last == "]" {
            guard Self.isIPv6Loopback(name.dropFirst().dropLast()) else { return nil }
            ipv4Tail = nil
        } else {
            let octets = name.split(separator: ".", omittingEmptySubsequences: false)
            guard octets.count == 4, octets[0] == "127" else { return nil }
            var tail: UInt32 = 0
            for item in octets.dropFirst() {
                guard item.count <= 3, item.count == 1 || item.first != "0",
                      item.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                      let value = UInt8(item) else { return nil }
                tail = tail << 8 | UInt32(value)
            }
            ipv4Tail = tail
        }
    }

    private static func isIPv6Loopback(_ name: Substring) -> Bool {
        // The only accepted value is ::1. Allow its expanded spellings,
        // but never an IPv4-mapped address, scope identifier or hostname.
        let parts = name.split(separator: ":", omittingEmptySubsequences: false)
        guard let last = parts.last, last.count <= 4, last.last == "1",
              last.dropLast().allSatisfy({ $0 == "0" }) else { return false }
        let omitted = parts.dropLast().filter(\.isEmpty).count
        if omitted == 0 {
            guard parts.count == 8 else { return false }
        } else {
            let startsCompressed = name.hasPrefix("::")
            guard (startsCompressed || name.first != ":"), omitted == (startsCompressed ? 2 : 1),
                  parts.count - omitted < 8 else { return false }
        }
        return parts.dropLast().allSatisfy { $0.count <= 4 && $0.allSatisfy { $0 == "0" } }
    }

    /// Called only by the interaction export worker. The native function
    /// repeats the loopback restriction and does not use a system proxy.
    @discardableResult
    package func post(_ json: String) -> Bool {
        #if !os(WASI) && canImport(CRuneProcwatch)
        return json.withCString { bytes in
            rune_perf_post_local(ipv4Tail == nil, ipv4Tail ?? 0, port,
                                 UnsafeRawPointer(bytes).assumingMemoryBound(to: UInt8.self), json.utf8.count)
        }
        #else
        return false
        #endif
    }
}

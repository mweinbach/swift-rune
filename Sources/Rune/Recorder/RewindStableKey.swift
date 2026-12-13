// crates/rune/src/rewind/tape/name.rs

/// Local runtime IDs change when a subtree is remounted. Keep the exact UTF-8
/// identity of its path without retaining the path (which may contain secrets).
/// The low bits of neither digest alone identify a slot.
struct RewindStableKey: Sendable, Hashable, Codable {
    let primary: UInt64
    let secondary: UInt64

    private static let tagMask = UInt64(3) << 62

    private static func mix(_ seed: UInt64) -> UInt64 {
        var h = (seed ^ (seed >> 30)) &* 0xbf58_476d_1ce4_e5b9
        h = (h ^ (h >> 27)) &* 0x94d0_49bb_1331_11eb
        return h ^ (h >> 31)
    }

    static func forPath(_ path: String, nodeID: UInt64) -> Self {
        guard !path.isEmpty else { return raw(nodeID) }
        return hash(path, tag: 0)
    }

    private static func hash(_ string: String, tag: UInt64) -> Self {
        let bytes = string.utf8
        var first: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bytes {
            first = (first ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        var second = 0x9e37_79b9_7f4a_7c15 ^ (UInt64(bytes.count) &* 0x517c_c1b7_2722_0a95)
        for byte in bytes.reversed() {
            second = ((second << 13) | (second >> 51)) ^ UInt64(byte)
            second &*= 0xff51_afd7_ed55_8ccd
        }
        return Self(primary: tag | (mix(first) & ~tagMask), secondary: mix(second))
    }

    // The fourth namespace preserves Swift's label-only recording API. No
    // label bytes remain in the lookup table after switching privacy modes.
    static func label(_ text: String) -> Self { hash(text, tag: UInt64(1) << 62) }
    static func raw(_ nodeID: UInt64) -> Self {
        Self(primary: (UInt64(2) << 62) | (nodeID & ~tagMask), secondary: nodeID)
    }
    static func synthetic(_ id: UInt64) -> Self {
        Self(primary: tagMask | (id & ~tagMask), secondary: id)
    }

    var legacyID: UInt64? { primary >> 62 == 1 ? nil : secondary }
}

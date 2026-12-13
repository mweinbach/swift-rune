import Rune

/// Four recently used code-fence prefixes. Hold only a digest and fixed
/// sentinels so appending a token never pins a second copy of a large fence.
struct MarkdownOverflowPrefixes {
    struct Context: Equatable {
        let font: TextStyle
        let available: UInt32
        let epoch: UInt64
    }

    /// The two incremental hash lanes operate on little-endian words. An
    /// unfinished word is carried into the next extension, even on WASM32.
    struct PrefixHash {
        private var a: UInt64 = 0x9e37_79b9_7f4a_7c15
        private var b: UInt64 = 0xc2b2_ae3d_27d4_eb4f
        private var remainder: UInt64 = 0
        private var length = 0

        @inline(__always)
        private mutating func mix(_ word: UInt64) {
            let mul: UInt64 = 0x517c_c1b7_2722_0a95
            a = (((a << 5) | (a >> 59)) ^ word) &* mul
            b = (((b >> 11) | (b << 53)) ^ (word &* mul)) &* 0x94d0_49bb_1331_11eb
        }

        mutating func update(_ input: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) {
            let bytes = UnsafeRawBufferPointer(input)
            var i = range.lowerBound
            if length > 0 {
                while length < 8 && i < range.upperBound {
                    remainder |= UInt64(bytes[i]) << (length * 8)
                    length += 1
                    i += 1
                }
                if length < 8 { return }
                mix(remainder)
                remainder = 0
                length = 0
            }
            while i <= range.upperBound - 8 {
                mix(UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt64.self)))
                i += 8
            }
            while i < range.upperBound {
                remainder |= UInt64(bytes[i]) << (length * 8)
                length += 1
                i += 1
            }
        }

        func finish() -> MarkdownDigest128 {
            var h = self
            if h.length > 0 { h.mix(h.remainder ^ (UInt64(h.length) << 32)) }
            let lo = (h.a ^ (h.a >> 33)) &* 0xff51_afd7_ed55_8ccd
            let hi = (h.b ^ (h.b >> 30)) &* 0xbf58_476d_1ce4_e5b9
            return MarkdownDigest128(lo: lo ^ (lo >> 33), hi: hi ^ (hi >> 27))
        }
    }

    struct Entry {
        let context: Context
        private(set) var settled = 0
        var lastLength = 0
        private var hash = PrefixHash()
        private var head = SIMD16<UInt8>.zero
        private var tail = SIMD16<UInt8>.zero
        private(set) var overflows = false

        init(_ context: Context) { self.context = context }

        func matches(_ bytes: UnsafeBufferPointer<UInt8>, _ key: Context) -> Bool {
            guard key == context, bytes.count >= settled else { return false }
            let n = min(16, settled)
            for i in 0..<n where head[i] != bytes[i] || tail[i] != bytes[settled - n + i] { return false }
            var actual = PrefixHash()
            actual.update(bytes, 0..<settled)
            return actual.finish() == hash.finish()
        }

        mutating func extend(_ bytes: UnsafeBufferPointer<UInt8>, through end: Int, overflows: Bool) {
            if end > settled {
                hash.update(bytes, settled..<end)
                let n = min(16, end)
                if settled < 16 {
                    for i in 0..<n { head[i] = bytes[i] }
                }
                for i in 0..<n { tail[i] = bytes[end - n + i] }
                settled = end
            }
            self.overflows = self.overflows || overflows
            lastLength = bytes.count
        }
    }

    private var slots: [Entry] = []
    var count: Int { slots.count }

    mutating func take(_ bytes: UnsafeBufferPointer<UInt8>, _ key: Context) -> Entry? {
        var best: Int?
        for i in slots.indices.reversed() {
            if let best {
                let current = slots[best]
                if current.overflows && !slots[i].overflows { continue }
                if slots[i].overflows == current.overflows && slots[i].settled <= current.settled { continue }
            }
            if slots[i].matches(bytes, key) { best = i }
        }
        guard let best else { return nil }
        return slots.remove(at: best)
    }

    mutating func put(_ slot: Entry) {
        guard slot.settled > 0 else { return }
        if slots.count == 4 { slots.removeFirst() }
        slots.append(slot)
    }
}

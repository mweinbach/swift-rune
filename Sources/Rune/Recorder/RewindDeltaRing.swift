// crates/rune/src/rewind/tape/ring.rs

/// The mutable history is a byte tape. Entries can span chunks and use a
/// 37-bit header followed by zero to five signed deltas. A zero mask removes
/// the identity. Frozen clips still use absolute values and 32-bit words.
struct RewindDeltaRing: Sendable {
    typealias Q = RewindTape.Quantized
    static let chunkSize = 16 * 1024
    static let empty: Q = (0, 0, 0, 0, 0)

    fileprivate struct Chunk: Sendable {
        var bytes: [UInt8] = []
        var start: UInt16 = 0
        var end: UInt16 = 0
        var live: Int { Int(end - start) }
    }

    private var chunks = RewindDeque<Chunk>()
    private(set) var count = 0
    var chunkCount: Int { chunks.count }
    var heapBytes: Int { chunks.count * Self.chunkSize + chunks.heapBytes }

    @inline(__always)
    static func zigzag(_ n: Int32) -> UInt32 {
        UInt32(bitPattern: (n << 1) ^ (n >> 31))
    }

    @inline(__always)
    static func unzigzag(_ n: UInt32) -> Int32 {
        Int32(bitPattern: (n >> 1) ^ (0 &- (n & 1)))
    }

    @inline(__always)
    private static func encode(_ value: UInt64, into buffer: UnsafeMutableBufferPointer<UInt8>, at offset: inout Int) {
        var v = value
        while v >= 128 {
            buffer[offset] = UInt8(truncatingIfNeeded: v) | 0x80
            offset += 1
            v >>= 7
        }
        buffer[offset] = UInt8(v)
        offset += 1
    }

    /// A new or reappearing element is measured from zero, including any
    /// zero-valued fields. A continuing element writes only changed fields.
    @discardableResult
    mutating func append(id: UInt32, previous: Q?, next: Q) -> Bool {
        if let previous, previous == next { return false }
        let old = previous ?? Self.empty
        var mask: UInt32 = 0
        var deltas = Self.empty
        for field in 0..<5 {
            let before = RewindTape.field(old, at: field)
            let after = RewindTape.field(next, at: field)
            if previous == nil || before != after {
                mask |= 1 << field
                RewindTape.setField(&deltas, at: field, value: after &- before)
            }
        }
        append(id: id, mask: mask, deltas: deltas)
        return true
    }

    mutating func append(id: UInt32, mask: UInt32, deltas: Q) {
        // The largest possible entry has six header bytes and five
        // five-byte fields. No per-entry heap allocation is needed.
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 31) { out in
            var length = 0
            Self.encode((UInt64(id) << 5) | UInt64(mask & 31), into: out, at: &length)
            if mask != 0 {
                for f in 0..<5 where mask & (1 << f) != 0 {
                    let value = Self.zigzag(RewindTape.field(deltas, at: f))
                    Self.encode(UInt64(value), into: out, at: &length)
                }
            }
            var copied = 0
            while copied < length {
                if chunks.isEmpty || chunks[chunks.count - 1].end == Self.chunkSize {
                    chunks.append(Chunk(bytes: [UInt8](repeating: 0, count: Self.chunkSize)))
                }
                let index = chunks.count - 1
                let start = Int(chunks[index].end)
                let take = min(Self.chunkSize - start, length - copied)
                chunks[index].bytes.withUnsafeMutableBufferPointer {
                    $0.baseAddress!.advanced(by: start).update(from: out.baseAddress!.advanced(by: copied), count: take)
                }
                chunks[index].end = UInt16(start + take)
                copied += take
            }
            count += length
        }
    }

    mutating func truncate(to limit: Int) {
        var drop = max(0, count - max(0, limit))
        count -= drop
        while drop > 0 {
            let index = chunks.count - 1
            let available = chunks[index].live
            if drop >= available {
                chunks.popLast(replacingWith: Chunk())
                drop -= available
            } else {
                chunks[index].end -= UInt16(drop)
                break
            }
        }
    }

    mutating func trim(exact: Bool) { chunks.trim(minimum: 4, exact: exact) }
    mutating func trimForBudget() { chunks.trimForBudget(minimum: 4) }

    /// Cursors borrow the ring's immutable COW history. The caller can
    /// snapshot a clip outside the recorder lock while live writes continue.
    struct Cursor {
        fileprivate let chunks: RewindDeque<Chunk>
        fileprivate var index = 0
        fileprivate var offset: Int

        @inline(__always)
        private mutating func readByte() -> UInt8? {
            guard index < chunks.count else { return nil }
            let byte = chunks[index].bytes[offset]
            offset += 1
            if offset == chunks[index].end {
                index += 1
                offset = index < chunks.count ? Int(chunks[index].start) : 0
            }
            return byte
        }

        @inline(__always)
        private mutating func readUnsigned(remaining: inout Int) -> UInt64? {
            var result: UInt64 = 0, shift = 0
            while remaining > 0 {
                guard let b = readByte() else { return nil }
                remaining -= 1
                if shift < 64 { result |= UInt64(b & 127) << shift }
                if b & 128 == 0 { return result }
                shift += 7
            }
            return nil
        }

        mutating func decode(length: Int, _ body: (UInt32, UInt32, Q) -> Void) {
            var remaining = length
            while remaining > 0 {
                guard let head = readUnsigned(remaining: &remaining) else { return }
                let id = UInt32(truncatingIfNeeded: head >> 5)
                let mask = UInt32(head & 31)
                var deltas = RewindDeltaRing.empty
                if mask != 0 {
                    for f in 0..<5 where mask & (1 << f) != 0 {
                        guard let v = readUnsigned(remaining: &remaining) else { return }
                        let delta = RewindDeltaRing.unzigzag(UInt32(truncatingIfNeeded: v))
                        RewindTape.setField(&deltas, at: f, value: delta)
                    }
                }
                body(id, mask, deltas)
            }
        }
    }

    func cursor() -> Cursor {
        Cursor(chunks: chunks, offset: chunks.isEmpty ? 0 : Int(chunks[0].start))
    }

    private func decodePrefix(_ n: Int, _ body: (UInt32, UInt32, Q) -> Void) {
        var read = cursor()
        read.decode(length: n, body)
    }

    /// Release backing storage as soon as its last live byte is consumed.
    mutating func drain(length: Int, _ body: (UInt32, UInt32, Q) -> Void) {
        var remaining = min(count, max(0, length))
        if remaining == 0 { return }
        decodePrefix(remaining, body)
        count -= remaining
        while remaining > 0 {
            let live = chunks[0].live
            if remaining >= live {
                chunks.popFirst(replacingWith: Chunk())
                remaining -= live
            } else {
                chunks[0].start += UInt16(remaining)
                break
            }
        }
    }

    /// Identity compaction can shorten headers, so update each frame's byte count.
    mutating func remap(_ ids: [UInt32], frames: inout RewindDeque<RewindPackedMark>) {
        var rebuilt = Self()
        for k in 0..<frames.count {
            let start = rebuilt.count
            drain(length: Int(frames[k].byteCount)) { id, mask, deltas in
                let newID = ids[Int(id)]
                assert(newID != UInt32.max)
                rebuilt.append(id: newID, mask: mask, deltas: deltas)
            }
            frames[k].byteCount = UInt32(rebuilt.count - start)
        }
        assert(count == 0)
        self = rebuilt
    }
}

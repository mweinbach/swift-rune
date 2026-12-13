/// An active shared texture can still be referenced by older command buffers.
/// Keep the corresponding readers with each physical allocation. A replacement
/// catches up only writes it missed, excluding texels about to be overwritten.
final class PageTextureRing<Texture> {
    typealias Rect = SIMD4<UInt32>
    struct Spare {
        let texture: Texture
        let sequence: UInt64
    }

    let width: UInt32
    let height: UInt32
    private(set) var sequence: UInt64 = 1
    private(set) var spares: [Spare] = []
    private(set) var writes: [(sequence: UInt64, rect: Rect)] = []
    private var oldestSequence: UInt64 = 1
    static var steadySpareCount: Int { 3 }
    static var logLimit: Int { 64 }

    init(width: UInt32, height: UInt32) {
        self.width = width
        self.height = height
    }

    func park(_ texture: Texture, idle: (Texture) -> Bool) {
        spares.append(Spare(texture: texture, sequence: sequence))
        // A burst can leave more than three outstanding readers. Never
        // stall a submit to enforce the steady-state bound.
        trimExcess(idle: idle)
    }

    func trimExcess(idle: (Texture) -> Bool) {
        while spares.count > Self.steadySpareCount {
            var oldest: Int?
            for index in spares.indices where idle(spares[index].texture) {
                if let oldest, spares[index].sequence >= spares[oldest].sequence { continue }
                oldest = index
            }
            guard let oldest else { break }
            spares.remove(at: oldest)
        }
    }

    @discardableResult
    func trimIdle(idle: (Texture) -> Bool) -> Bool {
        let count = spares.count
        spares.removeAll { idle($0.texture) }
        return count != spares.count
    }

    func takeLatest(idle: (Texture) -> Bool) -> Spare? {
        var best: Int?
        for index in spares.indices where idle(spares[index].texture) {
            if let best, spares[index].sequence <= spares[best].sequence { continue }
            best = index
        }
        return best.map { spares.remove(at: $0) }
    }

    func record(_ rect: Rect) {
        guard rect.z != 0, rect.w != 0 else { return }
        sequence &+= 1
        // A new full slot replaces rather than extends the old history.
        writes.removeAll { ImageDirtyHistory.contains(rect, $0.rect) }
        if writes.count >= Self.logLimit {
            oldestSequence = max(oldestSequence, writes.removeFirst().sequence)
        }
        writes.append((sequence, rect))
    }

    func recordFullOverwrite() {
        oldestSequence = sequence
        writes.removeAll(keepingCapacity: true)
        record(Rect(0, 0, width, height))
    }

    func catchup(from previous: UInt64, incoming: [Rect], usedRows: UInt32, slotsCovered: Bool) -> [Rect] {
        guard !slotsCovered, width > 0, height > 0 else { return [] }
        func fromStart() -> [Rect] {
            guard usedRows > 0 else { return [] }
            return Self.excluding(incoming, from: [Rect(0, 0, width, min(height, usedRows))])
        }
        guard previous != 0, previous >= oldestSequence else { return fromStart() }
        var missed: [Rect] = []
        for write in writes where write.sequence > previous {
            if !missed.isEmpty { missed = Self.subtract(write.rect, from: missed) }
            missed.append(write.rect)
            if missed.count > Self.logLimit { return fromStart() }
        }
        return Self.excluding(incoming, from: missed)
    }

    private static func excluding(_ cuts: [Rect], from rects: [Rect]) -> [Rect] {
        var remaining = rects
        for cut in cuts {
            if remaining.isEmpty { break }
            remaining = subtract(cut, from: remaining)
        }
        return remaining
    }

    /// Four non-overlapping strips around the intersection. Widen endpoints
    /// so malformed coordinates cannot wrap over the opposite edge.
    static func subtract(_ cut: Rect, from rects: [Rect]) -> [Rect] {
        var result: [Rect] = []
        result.reserveCapacity(rects.count)
        func end(_ x: UInt32, _ width: UInt32) -> UInt32 {
            UInt32(clamping: UInt64(x) + UInt64(width))
        }
        let right = end(cut.x, cut.z), bottom = end(cut.y, cut.w)
        for rect in rects where rect.z != 0 && rect.w != 0 {
            let x2 = end(rect.x, rect.z), y2 = end(rect.y, rect.w)
            let x = max(rect.x, cut.x), y = max(rect.y, cut.y)
            let x1 = min(right, x2), y1 = min(bottom, y2)
            guard x < x1, y < y1 else {
                result.append(rect)
                continue
            }
            if y > rect.y { result.append(Rect(rect.x, rect.y, rect.z, y - rect.y)) }
            if y1 < y2 { result.append(Rect(rect.x, y1, rect.z, y2 - y1)) }
            if x > rect.x { result.append(Rect(rect.x, y, x - rect.x, y1 - y)) }
            if x1 < x2 { result.append(Rect(x1, y, x2 - x1, y1 - y)) }
        }
        return result
    }
}

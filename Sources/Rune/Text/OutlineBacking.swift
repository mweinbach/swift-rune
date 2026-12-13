import RunePerf

/// CPU backing retains row-aligned records for software rendering. GPU backing
/// keeps only the texels that have yet to be copied to an external texture.
public enum OutlineBacking: Sendable, Equatable {
    case cpu
    case gpu
}

/// An append-only span of texels. Addresses in glyph and band records remain
/// absolute when the front of the span has already moved to a GPU texture.
final class OutlineTexels {
    typealias Texel = SIMD4<UInt32>
    private static let gauge = MemoryGauge.heap("rune.text.outline")
    private static let width = Int(OutlineStore.width)
    private static let stride = MemoryLayout<Texel>.stride
    private static let growRows = 4
    private static let maxGrowRows = 64

    private let lease = MemoryLease.empty(gauge: OutlineTexels.gauge)
    private(set) var values: [Texel]
    private(set) var backing: OutlineBacking = .cpu
    private(set) var base = 0
    private(set) var used: Int
    private(set) var dirty: Range<Int>?

    init(_ values: [Texel] = [], used: Int? = nil) {
        self.values = values
        self.used = used ?? values.count
        if used == nil && !values.isEmpty {
            dirty = 0..<values.count
            syncGauge()
        }
    }

    private static func rowCount(_ count: Int) -> Int {
        (count + width - 1) / width
    }

    private static func padded(_ count: Int) -> Int {
        rowCount(count) * width
    }

    var rows: UInt32 { UInt32(clamping: Self.rowCount(max(used, base + values.count))) }
    var uploadedRows: UInt32 { UInt32(clamping: Self.rowCount(base)) }
    var cpuTexelBytes: Int { values.capacity * Self.stride }
    var trackedBytes: Int64 { lease.bytes }

    private(set) var tableBytes = 0

    func accountTables(_ bytes: Int) {
        guard bytes != tableBytes else { return }
        tableBytes = bytes
        syncGauge()
    }

    private func syncGauge() {
        lease.set(Int64(cpuTexelBytes + tableBytes))
    }

    func hasRecord(_ record: UInt32, hint: UInt32) -> Bool {
        func contains(_ index: UInt32, count: Int) -> Bool {
            guard let start = Int(exactly: index), start >= base else { return false }
            // Row-alignment padding is zero-filled and cannot name an
            // outline record or provide the final words of a packed hint.
            return start <= used - count && start - base <= values.count - count
        }
        return record != 0 && contains(record, count: 1) && (hint == 0 || contains(hint, count: 3))
    }

    func texel(_ index: UInt32) -> Texel {
        guard let address = Int(exactly: index), address >= base, address - base < values.count else { return .zero }
        return values[address - base]
    }

    func clear() {
        values = []
        used = 0
        base = 0
        dirty = nil
        syncGauge()
    }

    func reset(maxRows: UInt32, clearStorage: Bool) {
        guard backing == .cpu else {
            clear()
            return
        }
        let limit = Int(maxRows) * Self.width
        if values.count > limit { values.removeLast(values.count - limit) }
        used = values.isEmpty ? 0 : 1
        if clearStorage {
            values.withUnsafeMutableBufferPointer { buffer in buffer.update(repeating: .zero) }
            dirty = values.isEmpty ? nil : 0..<values.count
        } else {
            clampDirty()
        }
        syncGauge()
    }

    private func clampDirty() {
        guard let range = dirty else { return }
        let lower = max(range.lowerBound, base)
        let upper = min(range.upperBound, base + values.count)
        dirty = upper > lower ? lower..<upper : nil
    }

    /// Returns true if switching to CPU requires invalidating address lookups.
    func setBacking(_ next: OutlineBacking) -> Bool {
        guard backing != next else { return false }
        backing = next
        switch next {
        case .gpu:
            if let range = dirty {
                let lower = range.lowerBound <= 1 && base == 0 ? 0 : max(range.lowerBound, base)
                let upper = min(used, base + values.count)
                let firstDirty = max(range.lowerBound, lower)
                let lastDirty = min(range.upperBound, upper)
                if lastDirty > firstDirty {
                    values = Array(values[(lower - base)..<(upper - base)])
                    base = lower
                    dirty = firstDirty..<lastDirty
                } else {
                    discardUploaded()
                }
            } else {
                discardUploaded()
            }
        case .cpu:
            if base > 0 {
                clear()
                return true
            }
            let padded = Self.padded(used)
            if !values.isEmpty && padded > values.count {
                values.append(contentsOf: repeatElement(.zero, count: padded - values.count))
            }
        }
        syncGauge()
        return false
    }

    func push(_ incoming: [Texel], relative: Bool, limitRows: UInt32) -> UInt32? {
        let start = max(used, 1)
        let limit = Int(limitRows) * Self.width
        guard !incoming.isEmpty, incoming.count <= limit - start else { return nil }
        let end = start + incoming.count
        let local = start - base
        let target = backing == .cpu ? Self.padded(end) : end - base
        if relative, incoming[0].y >= UInt32(incoming.count) { return nil }
        if target > values.count {
            if backing == .cpu && target > values.capacity {
                let extra = min(Self.maxGrowRows * Self.width, max(Self.growRows * Self.width, target / 4))
                values.reserveCapacity(min(Self.padded(target + extra), limit))
            }
            values.append(contentsOf: repeatElement(.zero, count: target - values.count))
        }
        values.replaceSubrange(local..<(end - base), with: incoming)
        if relative {
            let headerCount = 1 + Int(incoming[0].y)
            for index in local..<(local + headerCount) { values[index].x &+= UInt32(start) }
        }
        used = end
        if let prior = dirty {
            dirty = min(prior.lowerBound, start)..<max(prior.upperBound, end)
        } else {
            dirty = start..<end
        }
        syncGauge()
        return UInt32(start)
    }

    /// Invalidating a partial CPU mirror forces the address tables to start over.
    func invalidate() -> Bool {
        if backing == .gpu && base > 0 {
            clear()
            return true
        }
        let end = min(used, base + values.count)
        dirty = end > base ? base..<end : nil
        return false
    }

    private func discardUploaded() {
        values = []
        base = used
        dirty = nil
        syncGauge()
    }

    /// Published frames may finish out of order. Retain every byte after the
    /// most recent acknowledged prefix, including subsequent CPU appends.
    func acceptUpload(through end: Int) {
        guard backing == .gpu, base < end, end <= used else { return }
        if end == used {
            discardUploaded()
        } else {
            values = Array(values.dropFirst(end - base))
            base = end
            clampDirty()
            syncGauge()
        }
    }

    func clearDirty() {
        dirty = nil
    }

    /// Split a linear interval into its first partial row, all intervening
    /// complete rows, and the last partial row. Each rectangle is packed.
    static func rectangles(
        _ range: Range<Int>,
        _ visit: (Int, Int, Int, Int, Range<Int>) throws -> Void
    ) rethrows {
        guard !range.isEmpty else { return }
        var next = range.lowerBound
        let column = next % width
        if column > 0 {
            let end = min(range.upperBound, next + width - column)
            try visit(column, next / width, end - next, 1, next..<end)
            next = end
        }
        let rows = (range.upperBound - next) / width
        if rows > 0 {
            let end = next + width * rows
            try visit(0, next / width, width, rows, next..<end)
            next = end
        }
        if next < range.upperBound {
            try visit(0, next / width, range.upperBound - next, 1, next..<range.upperBound)
        }
    }

    /// A failed upload leaves the dirty interval available for a retry.
    func drainDirtyRects(
        _ upload: (UInt32, UInt32, UInt32, UInt32, UnsafeRawBufferPointer) throws -> Void
    ) rethrows {
        clampDirty()
        if let dirty {
            try values.withUnsafeBytes { bytes in
                try Self.rectangles(dirty) { x, y, width, height, data in
                    let start = (data.lowerBound - base) * Self.stride
                    let end = (data.upperBound - base) * Self.stride
                    try upload(UInt32(x), UInt32(y), UInt32(width), UInt32(height),
                               UnsafeRawBufferPointer(rebasing: bytes[start..<end]))
                }
            }
        }
        self.dirty = nil
        if backing == .gpu { discardUploaded() }
    }

    /// Compatibility row upload. Once the start of a row is GPU-only, a
    /// partial row must be read through drainDirtyRects to avoid overwrites.
    func takeDirty() -> (UInt32, [UInt8])? {
        guard base == 0, let dirty else { return nil }
        self.dirty = nil
        let end = min(dirty.upperBound, values.count)
        guard end > dirty.lowerBound else { return nil }
        let y = dirty.lowerBound / Self.width
        let first = y * Self.width
        let last = min(Self.padded(end), values.count)
        let data = values.withUnsafeBytes {
            Array($0[(first * Self.stride)..<(last * Self.stride)])
        }
        return (UInt32(y), data)
    }

    private var trimTarget: Int {
        switch backing {
        case .cpu:
            let end = dirty?.upperBound ?? 0
            if used <= 1 && end == 0 { return 0 }
            let length = Self.padded(max(used, end))
            return values.capacity > length + Self.growRows * Self.width ? length : values.capacity
        case .gpu:
            if dirty == nil { return 0 }
            return values.capacity > values.count + Self.width ? values.count : values.capacity
        }
    }

    func cpuResidencyBytes() -> OwnerResidency {
        var result = OwnerResidency.zero
        let allocated = cpuTexelBytes
        guard allocated > 0 else { return result }
        let live = min(max(0, used - base), values.count) * Self.stride
        let pinned = min(allocated, trimTarget * Self.stride)
        result.addClassified(allocated: UInt64(allocated), used: UInt64(live),
                             pinned: UInt64(pinned), evictable: UInt64(allocated - pinned))
        return result
    }

    func trimUnused() {
        clampDirty()
        let target = trimTarget
        if target == 0 {
            if backing == .gpu { discardUploaded() }
            else { clear() }
            return
        }
        if backing == .cpu {
            let end = Self.padded(max(used, dirty?.upperBound ?? 0))
            if values.count > end { values.removeLast(values.count - end) }
        }
        if target < values.capacity {
            var compact: [Texel] = []
            compact.reserveCapacity(values.count)
            compact.append(contentsOf: values)
            values = compact
        }
        syncGauge()
    }
}

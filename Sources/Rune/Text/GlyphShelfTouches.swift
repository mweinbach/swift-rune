import RunePerf

/// A shelf starts all its masks on the same row, separated by at least
/// one texel of padding. Reserve one bit per pair of columns and allocate
/// bit rows only at the actual shelf starts. Accessed under GlyphAtlas.lock.
final class GlyphShelfTouches {
    private let wordsPerRow: Int
    private var offsets: [Int] = []
    private var touched: [UInt64] = []
    private let lease = MemoryLease.empty(gauge: TextMemory.atlas)
    private(set) var packed: UInt32 = 0
    private(set) var live: UInt32 = 0
    private(set) var previousLive: UInt32 = 0
    private(set) var lastActive: UInt32 = 0

    init(width: Int) {
        wordsPerRow = (max(1, width) - 1) / 128 + 1
    }

    private func startRow(_ y: Int) {
        if y >= offsets.count {
            offsets.append(contentsOf: repeatElement(-1, count: y + 1 - offsets.count))
        }
        guard offsets[y] < 0 else { return }
        offsets[y] = touched.count
        touched.append(contentsOf: repeatElement(0, count: wordsPerRow))
        lease.set(Int64(offsets.capacity * MemoryLayout<Int>.stride + touched.capacity * MemoryLayout<UInt64>.stride))
    }

    func insert(x: Int, y: Int, area: UInt32) {
        if x == 1 { startRow(y) }
        packed += min(UInt32.max - packed, area)
        touch(x: x, y: y, area: area)
    }

    @inline(__always)
    private func location(x: Int, y: Int) -> (Int, UInt64)? {
        guard x >= 1, y >= 1, y < offsets.count, offsets[y] >= 0, x / 128 < wordsPerRow else { return nil }
        return (offsets[y] + x / 128, UInt64(1) << ((x / 2) & 63))
    }

    @inline(__always)
    func touch(x: Int, y: Int, area: UInt32) {
        guard area != 0, let (word, bit) = location(x: x, y: y), touched[word] & bit == 0 else { return }
        touched[word] |= bit
        estimate(area)
    }

    /// Packed replay streams can supply only a total. They cannot account
    /// for more live area than the masks physically stored in this page.
    @inline(__always)
    func estimate(_ area: UInt32) {
        live += min(packed - live, area)
    }

    func forget(x: Int, y: Int, area: UInt32) {
        packed -= min(packed, area)
        if let (word, bit) = location(x: x, y: y), touched[word] & bit != 0 {
            touched[word] &= ~bit
            live -= min(live, area)
        }
        live = min(live, packed)
    }

    func clearKeepingCapacity() {
        offsets.removeAll(keepingCapacity: true)
        touched.removeAll(keepingCapacity: true)
        packed = 0
        live = 0
        previousLive = 0
        lastActive = 0
    }

    func trimUnused() {
        guard offsets.isEmpty && touched.isEmpty else { return }
        offsets = []
        touched = []
        lease.set(0)
    }

    func endFrame() {
        previousLive = live
        guard live != 0 else { return }
        lastActive = live
        live = 0
        for i in touched.indices { touched[i] = 0 }
    }
}

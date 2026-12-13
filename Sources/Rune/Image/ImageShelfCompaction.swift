import Foundation

/// Live shelf slots on page zero remain reusable for brief absences.
public let PAGE0_UNSHOWN_GRACE_FRAMES: UInt64 = 600

/// A moved slot in atlas texels. Both rectangles are x, y, width, height.
public struct RelocatedSlot: Equatable, Sendable {
    public let page: Int
    public let old: SIMD4<UInt32>
    public let new: SIMD4<UInt32>

    public init(page: Int, old: SIMD4<UInt32>, new: SIMD4<UInt32>) {
        self.page = page
        self.old = old
        self.new = new
    }
}

/// Each copy of a page keeps its own revision. New revisions come from the same
/// clock, so two independently edited Swift values never publish the same key.
final class ImagePageClock: @unchecked Sendable {
    private static let identifiers = ImagePageClock()
    private let lock = NSLock()
    private var current: UInt64 = 1

    static func allocate() -> UInt64 { identifiers.advance(returnPrevious: true) }

    func advance(returnPrevious: Bool = false) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let previous = current
        if previous != 0 { current &+= 1 }
        return returnPrevious ? previous : current
    }
}

extension PendingPageWrite {
    func placed(at target: SIMD4<UInt32>) -> PendingPageWrite {
        PendingPageWrite(
            x: target.x + (x - slot.x), y: target.y + (y - slot.y),
            w: w, h: h, bytes: bytes, slot: target
        )
    }
}

extension ImagePage {
    /// Keep complete bands together whenever dropping empty ones can achieve
    /// the same power-of-two height as a full height-sorted repack.
    mutating func compactShelves(at page: Int, live: [SIMD4<UInt32>]) -> [RelocatedSlot] {
        let target = Self.shelfHeight(for: shelves.usedRows)
        guard isShelf, target > IMAGE_PAGE_START_ROWS, !live.isEmpty else { return [] }
        let bands = Self.shelfHeight(for: shelves.liveRows)
        let maxHeight = live.reduce(0) { max($0, $1.w) }
        let area = live.reduce(UInt64(0)) { $0 + UInt64($1.z) * UInt64($1.w) }
        let rows = UInt32((area + UInt64(width) - 1) / UInt64(width))
        let minimum = Self.shelfHeight(for: max(rows, maxHeight))
        var placements: [SIMD4<UInt32>: SIMD4<UInt32>] = [:]
        if minimum < bands, minimum < target {
            var fresh = ImageShelfAllocator()
            for slot in live.sorted(by: Self.precedes) {
                guard let (x, y) = fresh.allocShelf(w: slot.z, h: slot.w) else { break }
                placements[slot] = SIMD4(x, y, slot.z, slot.w)
            }
            if placements.count == live.count, Self.shelfHeight(for: fresh.usedRows) < min(target, bands) {
                shelves = fresh
            } else {
                placements.removeAll(keepingCapacity: true)
            }
        }
        if placements.isEmpty {
            guard bands < target else { return [] }
            let shifts = shelves.compactBands()
            for old in live {
                placements[old] = SIMD4(old.x, shifts[old.y] ?? old.y, old.z, old.w)
            }
        }

        if !data.isEmpty { repackCPU(placements, rows: Self.shelfHeight(for: shelves.usedRows)) }
        for index in pending.indices {
            let write = pending[index]
            if let target = placements[write.slot] { pending[index] = write.placed(at: target) }
        }
        return live.compactMap { old in
            guard let new = placements[old], new != old else { return nil }
            return RelocatedSlot(page: page, old: old, new: new)
        }
    }

    private static func precedes(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> Bool {
        if a.w != b.w { return a.w > b.w }
        if a.z != b.z { return a.z > b.z }
        if a.y != b.y { return a.y < b.y }
        return a.x < b.x
    }

    private mutating func repackCPU(_ placements: [SIMD4<UInt32>: SIMD4<UInt32>], rows: UInt32) {
        let stride = Int(width) * 4
        var result = [UInt8](repeating: 0, count: stride * Int(rows))
        data.withUnsafeBytes { from in
            result.withUnsafeMutableBytes { to in
                guard let src = from.baseAddress, let dst = to.baseAddress else { return }
                for (old, new) in placements {
                    let rowBytes = Int(old.z) * 4
                    var read = Int(old.y) * stride + Int(old.x) * 4
                    var write = Int(new.y) * stride + Int(new.x) * 4
                    for _ in 0..<old.w {
                        guard read + rowBytes <= from.count, write + rowBytes <= to.count else { break }
                        (dst + write).copyMemory(from: src + read, byteCount: rowBytes)
                        read += stride
                        write += stride
                    }
                }
            }
        }
        data = result
    }
}

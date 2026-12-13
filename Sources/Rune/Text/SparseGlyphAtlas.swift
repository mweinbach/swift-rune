import Foundation
import RunePerf
import RuneRef

/// CPU backing keeps contiguous alpha rows. GPU backing keeps packed bitmap
/// masks and lets the renderer fill analytic glyphs directly in its texture.
public enum AtlasBacking: Sendable, Equatable {
    case cpu
    case gpu
}

/// Coordinates name the interior of the mask. A reusable icon has two clear
/// pixels on each side, ordinary glyphs have one.
struct SparseMaskSlot: Sendable, Equatable {
    let x: UInt16
    let y: UInt16
    let w: UInt16
    let h: UInt16
    let padding: UInt8

    init?(x: Int, y: Int, w: Int, h: Int, padding: Int = 1) {
        guard padding == 1 || padding == 2, x >= padding, y >= padding, w > 0, h > 0,
              let x = UInt16(exactly: x), let y = UInt16(exactly: y),
              let w = UInt16(exactly: w), let h = UInt16(exactly: h) else { return nil }
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.padding = UInt8(padding)
    }

    var key: UInt32 { UInt32(y) << 16 | UInt32(x) }
    var length: Int { Int(w) * Int(h) }
    var edges: SIMD4<Int> {
        let p = Int(padding)
        return SIMD4(Int(x) - p, Int(y) - p, Int(x) + Int(w) + p, Int(y) + Int(h) + p)
    }
}

private struct PackedMask: Sendable {
    let slot: SparseMaskSlot
    let offset: Int
    var written: UInt64

    /// Copy an interior into an arbitrary dense page or a tightly packed
    /// staging rectangle. Preserve caller-owned rows on mixed CPU pages.
    func blit(_ slab: [UInt8], into pixels: inout [UInt8], stride: Int,
              at origin: SIMD2<Int>, clearBorder: Bool, skipping: Range<Int>? = nil) {
        let w = Int(slot.w), h = Int(slot.h)
        let pad = clearBorder ? Int(slot.padding) : 0
        let rows = pixels.count / stride
        guard origin.x >= pad, origin.x + w + pad <= stride, origin.y >= pad,
              origin.y + h + pad <= rows else { return }
        pixels.withUnsafeMutableBufferPointer { dst in
            slab.withUnsafeBufferPointer { src in
                for dy in -pad..<(h + pad) {
                    let y = origin.y + dy
                    guard skipping?.contains(y) != true else { continue }
                    let line = dst.baseAddress!.advanced(by: y * stride + origin.x)
                    if dy < 0 || dy >= h {
                        line.advanced(by: -pad).update(repeating: 0, count: w + 2 * pad)
                    } else {
                        if pad > 0 {
                            line.advanced(by: -pad).update(repeating: 0, count: pad)
                            line.advanced(by: w).update(repeating: 0, count: pad)
                        }
                        line.update(from: src.baseAddress!.advanced(by: offset + dy * w), count: w)
                    }
                }
            }
        }
    }

    static let maxUploadBytes = 256 * 1024

    /// Reuse a single tightly packed strip for writes on one shelf. Grow to
    /// the required length explicitly so capacity doubling cannot exceed the cap.
    static func prepare(_ count: Int, scratch: inout [UInt8]) {
        precondition(count > 0 && count <= maxUploadBytes)
        if count > scratch.capacity {
            scratch = [UInt8](repeating: 0, count: count)
        } else {
            if count > scratch.count {
                scratch.append(contentsOf: repeatElement(0, count: count - scratch.count))
            } else {
                scratch.removeLast(scratch.count - count)
            }
            scratch.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        }
    }

    /// A large individual mask can exceed the strip cap. Carry its outer
    /// gutters through the split, without adding seams between bands.
    func send(_ slab: [UInt8], scratch: inout [UInt8],
              _ body: (SIMD4<Int>, UnsafeRawBufferPointer) throws -> Void) rethrows {
        let bounds = slot.edges
        let width = bounds.z - bounds.x
        let first = Int(slot.y), end = first + Int(slot.h)
        let rows = max(1, Self.maxUploadBytes / width)
        var top = bounds.y
        while top < bounds.w {
            let bottom = min(top + rows, bounds.w)
            Self.prepare(width * (bottom - top), scratch: &scratch)
            let low = max(top, first), high = min(bottom, end)
            if low < high {
                scratch.withUnsafeMutableBufferPointer { dst in
                    slab.withUnsafeBufferPointer { src in
                        for y in low..<high {
                            let i = (y - top) * width + Int(slot.padding)
                            let j = offset + (y - first) * Int(slot.w)
                            dst.baseAddress!.advanced(by: i).update(
                                from: src.baseAddress!.advanced(by: j), count: Int(slot.w)
                            )
                        }
                    }
                }
            }
            let rect = SIMD4(bounds.x, top, width, bottom - top)
            try scratch.withUnsafeBytes { try body(rect, $0) }
            top = bottom
        }
    }
}

/// Shared only by snapshots of one shelf generation. Device uploads can
/// finish out of order, and an old frame must never acknowledge a new shelf.
private final class SparseMaskReceipt: @unchecked Sendable {
    private let lock = NSLock()
    private var through: UInt64 = 0
    var completed: UInt64 { lock.withLock { through } }
    func acknowledge(_ revision: UInt64) { lock.withLock { through = max(through, revision) } }
}

struct SparseMaskStamp: Sendable, Equatable {
    fileprivate let receipt: SparseMaskReceipt
    fileprivate let revision: UInt64
    // Renderer-local evidence that this same texture received the analytic
    // fills retired by a later snapshot. Not part of the bitmap generation.
    var promoted: OutlineMaskReceipt?
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.receipt === rhs.receipt && lhs.revision == rhs.revision
    }
    func acknowledge() { receipt.acknowledge(revision) }
}

/// A settled GPU batch owns only the compact path descriptors needed to
/// reproduce an immutable frame on a different device or an explicit capture.
private struct SettledMaskBatch: Sendable {
    let revision: UInt64
    let receipt: OutlineMaskReceipt?
    let sources: OutlineSources
    var jobs: [QueuedOutlineFill]

    var bytes: Int { jobs.capacity * MemoryLayout<QueuedOutlineFill>.stride }

    func recover(_ job: QueuedOutlineFill) -> GlyphMaskReadback? {
        let start = SIMD2(Int(job.rect.x), Int(job.rect.y))
        let size = SIMD2(Int(job.rect.z), Int(job.rect.w))
        var scratch = DeferredGlyphMask.Scratch()
        return DeferredGlyphMask(job: job, origin: start, size: size, backing: .paths(sources))?.recover(&scratch)
    }

    func withMasks(_ body: (PackedMask, [UInt8]) throws -> Void) rethrows {
        for job in jobs {
            let r = job.rect
            guard let slot = SparseMaskSlot(x: Int(r.x), y: Int(r.y), w: Int(r.z), h: Int(r.w)),
                  let mask = recover(job) else { continue }
            try body(PackedMask(slot: slot, offset: 0, written: revision), mask.pixels)
        }
    }
}

/// Immutable page data shared by the frame, a CPU capture and any number of
/// renderers. Each device can request a full replay or only the changed slots.
final class SparseMaskSnapshot: R8AtlasSource {
    let width: Int
    let height: Int
    let stamp: SparseMaskStamp
    private let resetAt: UInt64
    private let entries: [PackedMask]
    private let slab: [UInt8]
    private let pending: [Int]
    private let pendingAfter: UInt64
    private let settled: [SettledMaskBatch]

    var byteCount: Int { width * height }
    var maskCount: Int { entries.count }

    fileprivate init(width: Int, height: Int, stamp: SparseMaskStamp, resetAt: UInt64,
                     entries: [PackedMask], slab: [UInt8], pending: [Int], pendingAfter: UInt64,
                     settled: [SettledMaskBatch]) {
        self.settled = settled
        self.width = width
        self.height = height
        self.stamp = stamp
        self.resetAt = resetAt
        self.entries = entries
        self.slab = slab
        self.pending = pending
        self.pendingAfter = pendingAfter
    }

    func makeTexels() -> [UInt8] {
        var result = [UInt8](repeating: 0, count: byteCount)
        for entry in entries {
            let origin = SIMD2(Int(entry.slot.x), Int(entry.slot.y))
            entry.blit(slab, into: &result, stride: width, at: origin, clearBorder: false)
        }
        for batch in settled {
            batch.withMasks { entry, bytes in
                let origin = SIMD2(Int(entry.slot.x), Int(entry.slot.y))
                entry.blit(bytes, into: &result, stride: width, at: origin, clearBorder: false)
            }
        }
        return result
    }

    func preserves(_ previous: SparseMaskStamp?) -> Bool {
        guard let previous, let receipt = previous.promoted, !needsReset(since: previous) else { return false }
        return settled.contains { $0.revision > previous.revision && $0.receipt === receipt }
    }

    func needsReset(since previous: SparseMaskStamp?) -> Bool {
        guard let previous, previous.receipt === stamp.receipt else { return true }
        return previous.revision < resetAt || previous.revision > stamp.revision
    }

    /// A caller acknowledges the stamp after every rectangle has succeeded.
    func upload(
        since previous: SparseMaskStamp?,
        scratch: inout [UInt8],
        _ body: (SIMD4<Int>, UnsafeRawBufferPointer) throws -> Void
    ) rethrows {
        if previous == stamp { return }
        let full = needsReset(since: previous)
        let after = previous?.revision ?? 0
        for batch in settled where full || batch.revision > after {
            if !full, let receipt = batch.receipt, receipt === previous?.promoted { continue }
            try batch.withMasks { entry, pixels in
                try entry.send(pixels, scratch: &scratch, body)
            }
        }
        let indexed = !full && after >= pendingAfter
        let count = indexed ? pending.count : entries.count
        func entry(at i: Int) -> PackedMask { entries[indexed ? pending[i] : i] }
        var i = 0
        while i < count {
            let first = entry(at: i)
            guard full || first.written > after else { i += 1; continue }
            var bounds = first.slot.edges
            var end = i + 1
            while end < count {
                let next = entry(at: end)
                guard full || next.written > after else { break }
                let edges = next.slot.edges
                // Only adjacent slots, in increasing order, can share an
                // upload. Gaps may contain a resident GPU-only glyph.
                guard edges.y == bounds.y, edges.x >= bounds.z - 1, edges.x <= bounds.z else { break }
                let bottom = max(bounds.w, edges.w)
                guard edges.z - bounds.x <= PackedMask.maxUploadBytes / (bottom - bounds.y) else { break }
                bounds.z = edges.z
                bounds.w = bottom
                end += 1
            }
            if end == i + 1 {
                try first.send(slab, scratch: &scratch, body)
            } else {
                let width = bounds.z - bounds.x, height = bounds.w - bounds.y
                PackedMask.prepare(width * height, scratch: &scratch)
                for position in i..<end {
                    let mask = entry(at: position)
                    let origin = SIMD2(Int(mask.slot.x) - bounds.x, Int(mask.slot.y) - bounds.y)
                    mask.blit(slab, into: &scratch, stride: width, at: origin, clearBorder: false)
                }
                let rect = SIMD4(bounds.x, bounds.y, width, height)
                try scratch.withUnsafeBytes { try body(rect, $0) }
            }
            i = end
        }
    }
}

extension R8Atlas {
    var sparseMasks: SparseMaskSnapshot? { deferredSource as? SparseMaskSnapshot }
}

/// A renderer may alternate between independent runtimes on the same device.
/// Recycled pages and different atlases must never share an upload epoch.
enum GlyphPageEpoch {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var last: UInt64 = 0

    static func next() -> UInt64 {
        lock.withLock {
            last = max(1, last &+ 1)
            return last
        }
    }
}

/// Mutable shelf metadata, accessed only under GlyphAtlas's lock. CPU slots
/// describe live allocations without duplicating their pixels. GPU slots
/// keep tightly packed masks, never the empty rows between their placements.
final class SparseMaskPage {
    // These counters include dense writes and deferred fills. The internal
    // sparse receipt below only covers bytes actually stored in the slab.
    private(set) var contentRevision: UInt64 = 0
    private(set) var drainedRevision: UInt64 = 0

    func didWrite() { contentRevision = max(1, contentRevision &+ 1) }
    func markDrained() {
        if !pendingWork && pendingFills.isEmpty { drainedRevision = contentRevision }
    }

    private var entries: [PackedMask] = []
    private var settled: [SettledMaskBatch] = []
    var fillReceipt: OutlineMaskReceipt?

    func receiptForCurrentFills() -> OutlineMaskReceipt {
        if let fillReceipt { return fillReceipt }
        let next = OutlineMaskReceipt()
        fillReceipt = next
        return next
    }

    var hasSettledMasks: Bool { !settled.isEmpty }

    func promote(_ jobs: [QueuedOutlineFill], sources: OutlineSources) {
        revision &+= 1
        settled.append(SettledMaskBatch(revision: revision, receipt: fillReceipt, sources: sources, jobs: jobs))
        fillReceipt = nil
    }

    /// Discard placements touched by the upload, including the transparent
    /// one-pixel border. Other masks on the shelf can be reused unchanged.
    func evictSettled(in rows: Range<Int>) -> [SIMD2<Int>: Int] {
        guard !settled.isEmpty else { return [:] }
        var evicted: [SIMD2<Int>: Int] = [:]
        for i in settled.indices {
            settled[i].jobs.removeAll { job in
                let r = job.rect
                guard Int(r.y) - 1 < rows.upperBound,
                      Int(r.y + r.w) + 1 > rows.lowerBound else { return false }
                evicted[SIMD2(Int(r.x), Int(r.y))] = Int(r.z) * Int(r.w)
                return true
            }
        }
        if !evicted.isEmpty {
            settled.removeAll { $0.jobs.isEmpty }
            if settled.isEmpty { settled = [] }
            revision &+= 1
        }
        return evicted
    }

    func settledDescriptor(origin: SIMD2<Int>, size: SIMD2<Int>) -> DeferredGlyphMask? {
        for batch in settled {
            for job in batch.jobs {
                if let item = DeferredGlyphMask(job: job, origin: origin, size: size, backing: .paths(batch.sources)) {
                    return item
                }
            }
        }
        return nil
    }

    func settledMask(origin: SIMD2<Int>, size: SIMD2<Int>) -> GlyphMaskReadback? {
        var scratch = DeferredGlyphMask.Scratch()
        return settledDescriptor(origin: origin, size: size)?.recover(&scratch)
    }

    private var slab: [UInt8] = []
    private var pending: [Int] = []
    private var index: [UInt32: Int] = [:]
    private var cpuSlots: [SparseMaskSlot] = []
    private var receipt = SparseMaskReceipt()
    private var revision: UInt64 = 0
    private var accepted: UInt64 = 0
    private var resetAt: UInt64 = 0
    private var lastOverwrite: UInt64 = 0
    private(set) var overwriteEpoch: UInt64 = 0

    /// A receipt that a skipped publication cannot erase. Page eviction
    /// changes the page epoch separately, so resets need no special value.
    func recordOverwrite() { overwriteEpoch &+= 1 }
    var pendingOverwrite: Bool { lastOverwrite > accepted }
    var pendingFills: Set<SIMD2<UInt32>> = []
    var dirtyRect: SIMD4<Int>?
    var resentByAtlas = false
    var external = false
    var externalRows = 0

    var hasMasks: Bool { !entries.isEmpty }
    var pendingWork: Bool { resetAt > accepted || !pending.isEmpty }
    var fullResend: Bool { resetAt > accepted }
    var acceptedStamp: SparseMaskStamp { SparseMaskStamp(receipt: receipt, revision: accepted) }
    var stamp: SparseMaskStamp { SparseMaskStamp(receipt: receipt, revision: revision) }

    func snapshot(width: Int, height: Int) -> SparseMaskSnapshot {
        SparseMaskSnapshot(width: width, height: height, stamp: stamp, resetAt: resetAt,
                           entries: entries, slab: slab, pending: pending, pendingAfter: accepted, settled: settled)
    }

    /// Returns true only if the current revision was uploaded in full.
    @discardableResult
    func acceptUploads() -> Bool {
        guard pendingWork else { return false }
        let end = min(receipt.completed, revision)
        guard end > accepted else { return false }
        accepted = end
        if end == revision {
            pending = []
            return true
        }
        pending.removeAll { entries[$0].written <= end }
        return false
    }

    func resend() {
        recordOverwrite()
        revision &+= 1
        resetAt = revision
    }

    func markDirty(_ edges: SIMD4<Int>, existingRows: (Int, Int)?) {
        if let rows = existingRows {
            guard let old = dirtyRect, old.y == rows.0, old.w == rows.1 else {
                dirtyRect = nil
                return
            }
            dirtyRect = SIMD4(min(old.x, edges.x), min(old.y, edges.y),
                              max(old.z, edges.z), max(old.w, edges.w))
        } else {
            dirtyRect = edges
        }
    }

    private func clearPacked(keepingCapacity: Bool = false) {
        settled.removeAll(keepingCapacity: keepingCapacity)
        entries.removeAll(keepingCapacity: keepingCapacity)
        slab.removeAll(keepingCapacity: keepingCapacity)
        pending.removeAll(keepingCapacity: keepingCapacity)
        index.removeAll(keepingCapacity: keepingCapacity)
        receipt = SparseMaskReceipt()
        revision = 0
        accepted = 0
        resetAt = 0
        lastOverwrite = 0
    }

    func evict() {
        contentRevision = 0
        drainedRevision = 0
        fillReceipt = nil
        clearPacked(keepingCapacity: true)
        cpuSlots.removeAll(keepingCapacity: true)
        pendingFills.removeAll(keepingCapacity: true)
        dirtyRect = nil
        resentByAtlas = false
        external = false
        externalRows = 0
    }

    func recordCPU(_ slot: SparseMaskSlot) {
        cpuSlots.append(slot)
    }

    func write(_ slot: SparseMaskSlot, bytes: [UInt8]) {
        precondition(bytes.count >= slot.length)
        revision &+= 1
        if let i = index[slot.key], entries[i].slot == slot {
            lastOverwrite = revision
            recordOverwrite()
            let offset = entries[i].offset
            slab.replaceSubrange(offset..<(offset + slot.length), with: bytes.prefix(slot.length))
            if entries[i].written <= accepted { pending.append(i) }
            entries[i].written = revision
            return
        }
        let i = entries.count
        entries.append(PackedMask(slot: slot, offset: slab.count, written: revision))
        slab.append(contentsOf: bytes.prefix(slot.length))
        index[slot.key] = i
        pending.append(i)
    }

    func mask(x: Int, y: Int, width: Int, height: Int) -> ArraySlice<UInt8>? {
        guard let slot = SparseMaskSlot(x: x, y: y, w: width, h: height),
              let i = index[slot.key] else { return nil }
        let entry = entries[i]
        guard entry.slot.w == slot.w, entry.slot.h == slot.h else { return nil }
        return slab[entry.offset..<(entry.offset + slot.length)]
    }

    /// Desktop shaping can assign several editing cells to one atlas tile.
    /// A cropped cell may therefore start inside a placement.
    func croppedMask(x: Int, y: Int, width: Int, height: Int) -> [UInt8]? {
        if let exact = mask(x: x, y: y, width: width, height: height) { return Array(exact) }
        for entry in entries {
            let dx = x - Int(entry.slot.x), dy = y - Int(entry.slot.y)
            let stride = Int(entry.slot.w)
            guard dx >= 0, dy >= 0, dx + width <= stride, dy + height <= Int(entry.slot.h) else { continue }
            var result: [UInt8] = []
            result.reserveCapacity(width * height)
            for row in dy..<(dy + height) {
                let first = entry.offset + row * stride + dx
                result.append(contentsOf: slab[first..<(first + width)])
            }
            return result
        }
        return nil
    }

    func migrateCPU(_ data: [UInt8], stride: Int) {
        let rows = data.count / stride
        entries.reserveCapacity(entries.count + cpuSlots.count)
        slab.reserveCapacity(slab.count + cpuSlots.reduce(0) { $0 + $1.length })
        for slot in cpuSlots {
            let x = Int(slot.x), y = Int(slot.y), w = Int(slot.w), h = Int(slot.h)
            guard x + w <= stride && y + h <= rows else { continue }
            if let i = index[slot.key], entries[i].slot == slot {
                for row in 0..<h {
                    let dst = entries[i].offset + row * w
                    let src = (y + row) * stride + x
                    slab.replaceSubrange(dst..<(dst + w), with: data[src..<(src + w)])
                }
                continue
            }
            index[slot.key] = entries.count
            entries.append(PackedMask(slot: slot, offset: slab.count, written: accepted))
            for row in 0..<h {
                let src = (y + row) * stride + x
                slab.append(contentsOf: data[src..<(src + w)])
            }
        }
        cpuSlots = []
        if !entries.isEmpty { resend() }
    }

    var requiredRows: Int {
        let packed = entries.reduce(0) { max($0, $1.slot.edges.w) }
        return settled.reduce(packed) { used, batch in
            batch.jobs.reduce(used) { max($0, Int($1.rect.y + $1.rect.w) + 1) }
        }
    }

    /// Restore the original shelf coordinates when returning to software.
    /// New external rows take precedence over overlapping sparse entries.
    func mergeCPU(into data: inout [UInt8], stride: Int, skipping: Range<Int>? = nil) -> Range<Int>? {
        var dirty: Range<Int>?
        for batch in settled {
            batch.withMasks { entry, bytes in write(entry.slot, bytes: bytes) }
        }
        for entry in entries {
            let slot = entry.slot
            cpuSlots.append(slot)
            if entry.written > accepted || fullResend {
                let edges = slot.edges
                dirty = min(edges.y, dirty?.lowerBound ?? edges.y)..<max(edges.w, dirty?.upperBound ?? edges.w)
            }
            let origin = SIMD2(Int(slot.x), Int(slot.y))
            entry.blit(slab, into: &data, stride: stride, at: origin, clearBorder: true, skipping: skipping)
        }
        clearPacked()
        return dirty
    }

    private static let indexStride = MemoryLayout<UInt32>.stride + MemoryLayout<Int>.stride
    private static let entryStride = MemoryLayout<PackedMask>.stride
    private static let slotStride = MemoryLayout<SparseMaskSlot>.stride
    private static let pendingStride = MemoryLayout<Int>.stride

    private var settledBytes: Int {
        settled.reduce(settled.capacity * MemoryLayout<SettledMaskBatch>.stride) { $0 + $1.bytes }
    }

    var heapBytes: Int {
        let packed = settledBytes + slab.capacity + entries.capacity * Self.entryStride + index.capacity * Self.indexStride
        return packed + pending.capacity * Self.pendingStride + cpuSlots.capacity * Self.slotStride
    }

    func residency() -> AtlasCpuResidency {
        let allocated = heapBytes
        guard allocated > 0 else { return .zero }
        let packed = settledBytes + slab.count + entries.count * Self.entryStride + index.count * Self.indexStride
        let used = packed + pending.count * Self.pendingStride + cpuSlots.count * Self.slotStride
        var reclaimable = 0
        if entries.isEmpty {
            let reserved = settled.isEmpty ? 0 : settledBytes
            reclaimable = allocated - reserved - (cpuSlots.isEmpty ? 0 : cpuSlots.capacity * Self.slotStride)
        } else {
            reclaimable = pending.isEmpty ? pending.capacity * Self.pendingStride : 0
            if cpuSlots.isEmpty { reclaimable += cpuSlots.capacity * Self.slotStride }
            if settled.isEmpty { reclaimable += settledBytes }
            reclaimable += max(0, slab.capacity - max(4096, 2 * slab.count))
            reclaimable += max(0, entries.capacity - max(32, 2 * entries.count)) * Self.entryStride
            reclaimable += max(0, index.capacity - max(32, 2 * index.count)) * Self.indexStride
        }
        var result = AtlasCpuResidency.zero
        result.addClassified(allocated: UInt64(allocated), used: UInt64(min(allocated, used)),
                             pinned: UInt64(allocated - reclaimable), evictable: UInt64(reclaimable))
        return result
    }

    func trimUnused() {
        if settled.isEmpty { settled = [] }
        if pendingFills.isEmpty { pendingFills = [] }
        if cpuSlots.isEmpty { cpuSlots = [] }
        if pending.isEmpty { pending = [] }
        if entries.isEmpty {
            slab = []
            entries = []
            index = [:]
            return
        }
        if slab.capacity > max(4096, 2 * slab.count) { slab = slab.map { $0 } }
        if entries.capacity > max(32, 2 * entries.count) { entries = entries.map { $0 } }
        if index.capacity > max(32, 2 * index.count) {
            index = Dictionary(uniqueKeysWithValues: index.map { ($0.key, $0.value) })
        }
    }
}

final class SparseGlyphStorage {
    private let lease = MemoryLease.empty(gauge: TextMemory.atlas)
    private(set) var pages = [SparseMaskPage()]
    var backing: AtlasBacking = .cpu
    var measuredBytes: Int { Int(lease.bytes) }

    func sync(bytes: Int) { lease.set(Int64(bytes)) }
    func appendPage() { pages.append(SparseMaskPage()) }
    func removeLast() { pages.removeLast() }
    func release() {
        pages = [SparseMaskPage()]
        lease.set(0)
    }
}

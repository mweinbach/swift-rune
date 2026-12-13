import Foundation

/// Offsets for isolated layer projections and compositing vertices. A
/// device may require a larger alignment than the 16-byte projection.
public enum LayerSlabLayout {
    public static let projectionBytes: UInt64 = 16
    public static let quadStride: UInt64 = 128
    public static let initialCapacity: UInt32 = 16
    public static let maximumCapacity: UInt32 = 1 << 24

    public static func alignedProjectionStride(_ minimumUniformAlignment: UInt32) -> UInt64 {
        let raw = max(4, UInt64(minimumUniformAlignment))
        return max(projectionBytes, 1 << (UInt64.bitWidth - (raw - 1).leadingZeroBitCount))
    }

    public static func projectionOffset(slot: UInt32, stride: UInt64) -> UInt64 {
        UInt64(slot) * stride
    }

    public static func quadOffset(slot: UInt32) -> UInt64 {
        UInt64(slot) * quadStride
    }

    public static func nextCapacity(_ needed: UInt32) -> UInt32 {
        let count = min(maximumCapacity, max(initialCapacity, needed))
        return 1 << (UInt32.bitWidth - (count - 1).leadingZeroBitCount)
    }
}

/// A target copy keeps its slot alive. Freed slots are always consumed
/// lowest first so parked siblings cannot leave an unbounded high tail.
private final class LayerSlotPool {
    private var next = 0
    private var free: [Int] = []

    var liveCount: Int { next - free.count }

    func clear() {
        next = 0
        free = []
    }

    func claim() -> (index: Int, recycled: Bool)? {
        if !free.isEmpty { return (popLowest(), true) }
        guard next < Int(LayerSlabLayout.maximumCapacity) else { return nil }
        defer { next += 1 }
        return (next, false)
    }

    func release(_ index: Int) {
        var child = free.count
        free.append(index)
        while child > 0 {
            let parent = (child - 1) / 2
            if free[parent] <= index { break }
            free[child] = free[parent]
            child = parent
        }
        free[child] = index
    }

    private func popLowest() -> Int {
        let result = free[0]
        let last = free.removeLast()
        if free.isEmpty { return result }
        var parent = 0
        while parent * 2 + 1 < free.count {
            var child = parent * 2 + 1
            if child + 1 < free.count && free[child + 1] < free[child] { child += 1 }
            if last <= free[child] { break }
            free[parent] = free[child]
            parent = child
        }
        free[parent] = last
        return result
    }

    func lower(_ index: Int) -> Int? {
        guard let lowest = free.first, lowest < index else { return nil }
        let moved = popLowest()
        release(index)
        return moved
    }

    /// Shrink at one quarter occupancy, leaving 2x room for a later burst.
    func compact(capacity: Int) -> (capacity: Int, high: Int, free: [Int])? {
        guard capacity > Int(LayerSlabLayout.initialCapacity), liveCount <= capacity / 4 else { return nil }
        var sorted = free.sorted()
        var high = next
        while high > 0 && sorted.last == high - 1 {
            high -= 1
            sorted.removeLast()
        }
        guard high <= capacity / 4 else { return nil }
        let newCapacity = Int(LayerSlabLayout.nextCapacity(UInt32(high * 2)))
        guard newCapacity < capacity else { return nil }
        next = high
        free = sorted.map { $0 }
        return (newCapacity, high, free)
    }
}

final class LayerSlabSlot {
    fileprivate let pool: LayerSlotPool
    fileprivate(set) var index: Int

    fileprivate init(pool: LayerSlotPool, index: Int) {
        self.pool = pool
        self.index = index
    }

    deinit { pool.release(index) }
}

enum LayerSlabPlane { case projection, quad }

/// A dense mirror keeps GPU writes contiguous. The geometry and its
/// receipts are separate arrays, so the quad plane can be copied directly.
private struct LayerSlabPlaneData<Value: BitwiseCopyable> {
    var values: [Value] = []
    var metadata: [LayerDescriptorMeta] = []
    var dirty: ClosedRange<Int>?
    let empty: Value

    mutating func resize(_ capacity: Int) {
        if capacity < values.count {
            values = Array(values.prefix(capacity))
            metadata = Array(metadata.prefix(capacity))
        } else {
            values.append(contentsOf: repeatElement(empty, count: capacity - values.count))
            metadata.append(contentsOf: repeatElement(LayerDescriptorMeta(), count: capacity - metadata.count))
        }
        dirty = nil
        for index in metadata.indices {
            metadata[index].replacedBuffer()
            if metadata[index].hasBytes { mark(index) }
        }
    }

    mutating func mark(_ index: Int) {
        if let range = dirty {
            dirty = min(range.lowerBound, index)...max(range.upperBound, index)
        } else {
            dirty = index...index
        }
    }

    mutating func stage(_ value: Value, at index: Int, context: LayerDescriptorContext,
                        commit: LayerDescriptorCommit) {
        let same = metadata[index].valid(for: context) && equalDescriptor(values[index], value)
        if same && metadata[index].confirmed(for: context) {
            commit.note(wrote: false)
            return
        }
        if !same {
            values[index] = value
            metadata[index].stage(context)
        }
        mark(index)
        commit.note(wrote: true)
    }

    mutating func reupload(_ index: Int, context: LayerDescriptorContext, commit: LayerDescriptorCommit) {
        guard metadata[index].hasBytes else { return }
        stage(values[index], at: index, context: context, commit: commit)
    }

    mutating func flushed(_ range: ClosedRange<Int>, context: LayerDescriptorContext, commit: LayerDescriptorCommit) {
        for index in range { metadata[index].record(context, into: commit) }
        dirty = nil
    }
}

/// Storage for one independently submitted buffer pair. Native Metal
/// carries viewport and color flags alongside the projection, so its
/// projection record is RenderGlobals. A plain projection uses SIMD4.
final class LayerSlabs<Projection: BitwiseCopyable> {
    typealias Writer = (_ plane: LayerSlabPlane, _ offset: Int, _ bytes: UnsafeRawBufferPointer) -> Void
    private let pool = LayerSlotPool()
    private var projections: LayerSlabPlaneData<Projection>
    private var quads = LayerSlabPlaneData(empty: RenderInstance.zero)
    private var projectionScratch: [UInt8] = []
    private(set) var generation: UInt64 = 0
    let projectionStride: Int
    var capacity: Int { projections.values.count }
    var liveSlots: Int { pool.liveCount }
    var bufferBytes: (projection: Int, quad: Int) { (capacity * projectionStride, capacity * Int(LayerSlabLayout.quadStride)) }

    init(emptyProjection: Projection, alignment: UInt32) {
        let stride = Int(LayerSlabLayout.alignedProjectionStride(alignment))
        let bytes = MemoryLayout<Projection>.stride
        projectionStride = (bytes + stride - 1) / stride * stride
        projections = LayerSlabPlaneData(empty: emptyProjection)
    }

    func allocate() -> LayerSlabSlot? {
        guard let claimed = pool.claim() else { return nil }
        let index = claimed.index
        if index >= capacity {
            let grown = Int(LayerSlabLayout.nextCapacity(UInt32(index + 1)))
            guard grown <= Int.max / max(projectionStride, Int(LayerSlabLayout.quadStride)) else {
                pool.release(index)
                return nil
            }
            resize(grown)
        } else if claimed.recycled {
            reset(index)
        }
        return LayerSlabSlot(pool: pool, index: index)
    }

    private func resize(_ capacity: Int) {
        generation &+= 1
        projections.resize(capacity)
        quads.resize(capacity)
    }

    private func reset(_ index: Int) {
        projections.metadata[index].reset()
        quads.metadata[index].reset()
    }

    func lower(_ slot: LayerSlabSlot) -> Bool {
        guard slot.pool === pool, let lower = pool.lower(slot.index) else { return false }
        reset(slot.index)
        reset(lower)
        slot.index = lower
        return true
    }

    @discardableResult
    func shrinkScratch() -> Bool {
        projectionScratch = []
        guard let result = pool.compact(capacity: capacity) else { return false }
        for index in result.free { reset(index) }
        for index in result.high..<result.capacity { reset(index) }
        resize(result.capacity)
        return true
    }

    @discardableResult
    func clear() -> Bool {
        guard liveSlots == 0 else { return false }
        projectionScratch = []
        pool.clear()
        resize(0)
        return true
    }

    func invalidate() {
        for i in projections.metadata.indices {
            projections.metadata[i].invalidate()
            quads.metadata[i].invalidate()
        }
    }

    func confirmed(_ plane: LayerSlabPlane, at index: Int, context: LayerDescriptorContext) -> Bool {
        guard projections.metadata.indices.contains(index) else { return false }
        switch plane {
        case .projection: return projections.metadata[index].confirmed(for: context)
        case .quad: return quads.metadata[index].confirmed(for: context)
        }
    }

    func matchesProjection(_ value: Projection, at index: Int) -> Bool {
        projections.metadata[index].hasBytes && equalDescriptor(projections.values[index], value)
    }

    func writeProjection(_ value: Projection, at index: Int, context: LayerDescriptorContext,
                         commit: LayerDescriptorCommit) {
        projections.stage(value, at: index, context: context, commit: commit)
    }

    func writeQuad(_ value: RenderInstance, at index: Int, context: LayerDescriptorContext,
                   commit: LayerDescriptorCommit) {
        quads.stage(value, at: index, context: context, commit: commit)
    }

    func reupload(_ plane: LayerSlabPlane, at index: Int, context: LayerDescriptorContext,
                  commit: LayerDescriptorCommit) {
        switch plane {
        case .projection: projections.reupload(index, context: context, commit: commit)
        case .quad: quads.reupload(index, context: context, commit: commit)
        }
    }

    /// At most one upload per plane. All dirty offsets and the gaps between
    /// them are retired under the same concrete command's completion fence.
    func flush(context: LayerDescriptorContext, commit: LayerDescriptorCommit, write: Writer) {
        if let range = projections.dirty {
            let size = range.count * projectionStride
            if projectionScratch.count < size {
                projectionScratch.append(contentsOf: repeatElement(0, count: size - projectionScratch.count))
            }
            projectionScratch.withUnsafeMutableBytes { output in
                for i in range {
                    let offset = (i - range.lowerBound) * projectionStride
                    output.storeBytes(of: projections.values[i], toByteOffset: offset, as: Projection.self)
                }
                write(.projection, range.lowerBound * projectionStride, UnsafeRawBufferPointer(rebasing: output.prefix(size)))
            }
            projections.flushed(range, context: context, commit: commit)
        }
        if let range = quads.dirty {
            quads.values[range].withUnsafeBytes {
                write(.quad, range.lowerBound * Int(LayerSlabLayout.quadStride), $0)
            }
            quads.flushed(range, context: context, commit: commit)
        }
    }
}

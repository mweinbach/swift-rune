import RunePerf

/// Per-renderer CPU bookkeeping. Driver-resident bytes are counted separately
/// by GpuResourceUsage, including on unified-memory devices.
final class RenderHeapStorage {
    static let layers = MemoryGauge.heap("rune.render.layers_cpu")
    static let staging = MemoryGauge.heap("rune.render.staging_cpu")

    private let lease: MemoryLease
    init(_ gauge: MemoryGauge) { lease = .empty(gauge: gauge) }

    var bytes: Int { Int(clamping: lease.bytes) }

    func set(_ bytes: Int) {
        lease.set(Int64(clamping: max(0, bytes)))
    }

    static func mapBytes<Key, Value>(_ map: [Key: Value]) -> Int {
        map.capacity * (MemoryLayout<Key>.stride + MemoryLayout<Value>.stride)
    }
}

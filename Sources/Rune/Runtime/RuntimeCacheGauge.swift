import RunePerf

/// One lease per cache owner. A registry that has never hosted a retained
/// region and a tree that has never served a reader need no allocation.
struct RuntimeCacheGauge {
    static let retained = MemoryGauge.heap("rune.runtime.retained")
    static let accessibility = MemoryGauge.heap("rune.runtime.a11y")

    private(set) var lease: MemoryLease?
    var bytes: Int64 { lease?.bytes ?? 0 }

    mutating func release() {
        lease?.release()
        lease = nil
    }

    mutating func set(_ gauge: MemoryGauge, _ estimate: @autoclosure () -> Int) {
        guard Procwatch.gaugesEnabled() else { return }
        let value = Int64(clamping: estimate())
        if let lease { lease.set(value) }
        else if value > 0 { lease = gauge.track(value) }
    }
}

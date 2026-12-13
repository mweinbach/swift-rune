/// Detect whether a normal allocation and deallocation are visible in glibc's
/// allocator counters. A foreign allocator may still expose glibc symbols.
struct WindowHeapSample: Equatable, Sendable {
    var arena: UInt64
    var mapped: UInt64 = 0
}

enum WindowHeapProbe: Equatable, Sendable {
    case confirmed
    case foreign
    case inconclusive
    case allocationFailed

    struct Sizes: Sendable {
        var primary = 32 * 1024
        var mapped = MemoryLayout<Int>.size == 8 ? 64 * 1024 * 1024 : 4 * 1024 * 1024
        var lowMemory: Int? = MemoryLayout<Int>.size == 8 ? 4 * 1024 * 1024 : nil
    }

    /// Only definitive results are cached. A failed allocation or concurrent
    /// heap activity can be retried on the next rest.
    enum Cache: Sendable {
        case unknown, glibc, foreign

        mutating func resolve(_ probe: () -> WindowHeapProbe?) -> Bool {
            switch self {
            case .glibc: return true
            case .foreign: return false
            case .unknown:
                switch probe() {
                case .confirmed: self = .glibc
                case .foreign, nil: self = .foreign
                case .inconclusive, .allocationFailed: return false
                }
                return self == .glibc
            }
        }
    }

    private static let maximumDelta: UInt64 = 1 << 30

    private static func matched(
        _ before: UInt64, _ during: UInt64, _ after: UInt64,
        minimum: UInt64, mask: UInt64
    ) -> Bool {
        let grew = (during &- before) & mask
        let shrank = (during &- after) & mask
        return grew >= minimum && grew < maximumDelta && shrank >= minimum && shrank < maximumDelta
    }

    static func sampleTier(
        size: Int, minimum: Int, mask: UInt64,
        sample: () -> WindowHeapSample,
        allocate: (Int) -> Bool, release: () -> Void,
        retry: (Int, Bool) -> Void
    ) -> Self {
        guard size > 0, minimum > 0, UInt64(minimum) < maximumDelta else { return .inconclusive }
        var hits = 0, quietMisses = 0, completed = 0
        var noisy = false
        for attempt in 0..<8 {
            if attempt > 0 { retry(attempt, noisy) }
            let before = sample()
            guard allocate(size) else { continue }
            let during = sample()
            release()
            let after = sample()
            completed += 1

            // Compare each channel independently. An unrelated arena free can
            // cancel a perfectly visible mmap allocation in a combined total.
            if matched(before.mapped, during.mapped, after.mapped, minimum: UInt64(minimum), mask: mask)
                || matched(before.arena, during.arena, after.arena, minimum: UInt64(minimum), mask: mask) {
                hits += 1
                if hits >= 2 { return .confirmed }
                quietMisses = 0
                continue
            }
            let moved = (before.mapped ^ during.mapped) | (during.mapped ^ after.mapped)
                | (before.arena ^ during.arena) | (during.arena ^ after.arena)
            if moved & mask != 0 {
                noisy = true
                quietMisses = 0
            } else {
                quietMisses += 1
                if !noisy && hits == 0 && quietMisses >= 2 { return .foreign }
            }
        }
        if completed == 0 { return .allocationFailed }
        return noisy || hits > 0 || quietMisses < 2 ? .inconclusive : .foreign
    }

    static func probe(
        sizes: Sizes = Sizes(), mask: UInt64,
        sample: () -> WindowHeapSample,
        allocate: (Int) -> Bool, release: () -> Void,
        retry: (Int, Bool) -> Void
    ) -> Self {
        func tier(_ size: Int, minimum: Int) -> Self {
            sampleTier(size: size, minimum: minimum, mask: mask, sample: sample,
                       allocate: allocate, release: release, retry: retry)
        }
        let primary = tier(sizes.primary, minimum: sizes.primary)
        if primary == .confirmed { return primary }
        let mapped = tier(sizes.mapped, minimum: sizes.mapped / 2)
        if mapped != .allocationFailed { return mapped }
        if let fallback = sizes.lowMemory {
            let lowMemory = tier(fallback, minimum: fallback / 2)
            if lowMemory != .allocationFailed { return lowMemory }
        }
        return primary == .foreign ? .foreign : .inconclusive
    }
}

enum PostCompileTrim: Sendable {
    case pending, running, done

    mutating func start() -> Bool {
        guard self == .pending else { return false }
        self = .running
        return true
    }

    mutating func finish(completed: Bool) {
        if self == .running { self = completed ? .done : .pending }
    }
}

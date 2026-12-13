/// Numeric reducers shared by the live panel and applications recording
/// their own metrics. Samples stay in fixed-size inline storage.
public let latencyWindow = 1_000
public let latencyBins = 256

public enum Quantile: String, CaseIterable, Sendable, Codable {
    case p50, p95, p99, p995

    /// One-based nearest rank. An empty window has no quantile.
    public func rank(_ count: Int) -> Int {
        let numerator: Int
        let denominator: Int
        switch self {
        case .p50: (numerator, denominator) = (1, 2)
        case .p95: (numerator, denominator) = (19, 20)
        case .p99: (numerator, denominator) = (99, 100)
        case .p995: (numerator, denominator) = (199, 200)
        }
        let (product, overflow) = max(count, 0).multipliedReportingOverflow(by: numerator)
        let n = overflow ? Int.max : product
        return max(1, n / denominator + (n % denominator > 0 ? 1 : 0))
    }
}

public struct BinRange: Sendable, Equatable {
    public let lower: Duration
    public let upperExclusive: Duration?

    public init(lower: Duration, upperExclusive: Duration?) {
        self.lower = lower
        self.upperExclusive = upperExclusive
    }

    public func contains(_ value: Duration) -> Bool {
        value >= lower && (upperExclusive.map { value < $0 } ?? true)
    }
}

public enum BudgetVerdict: Sendable, Equatable {
    case warming(count: Int, target: Int)
    case calm
    case breach
}

/// Stores the last 1,000 samples as saturating UInt32 nanoseconds.
/// The budget comparison uses each original duration, even above 4.295 seconds.
public struct LatencyHistogram: Sendable {
    public let budget: Duration
    public private(set) var count = 0
    public private(set) var breaches = 0
    public var isEmpty: Bool { count == 0 }

    private var samples = InlineTen(repeating: InlineTen(repeating: InlineTen<UInt32>(repeating: 0)))
    private var breachBits = Inline16<UInt64>(repeating: 0)
    private var bins = Inline256<UInt16>(repeating: 0)
    private var head = 0
    private var nanos: UInt64 = 0

    public init(budget: Duration) {
        self.budget = Swift.max(budget, .zero)
    }

    public mutating func push(_ duration: Duration) {
        store(duration, at: head, replacing: count == latencyWindow)
        if count < latencyWindow { count += 1 }
        head = (head + 1) % latencyWindow
    }

    /// Replaces the newest sample in constant time without advancing the
    /// window. Post-frame work can change both its bin and breach status.
    @discardableResult
    public mutating func replaceLatest(_ duration: Duration) -> Bool {
        guard count > 0 else { return false }
        store(duration, at: head == 0 ? latencyWindow - 1 : head - 1, replacing: true)
        return true
    }

    private mutating func store(_ duration: Duration, at index: Int, replacing: Bool) {
        let work = Swift.max(duration, .zero)
        let ns = Self.nanoseconds(work)
        let word = index >> 6
        let bit = UInt64(1) << (index & 63)
        if replacing {
            let old = samples[index / 100][index / 10 % 10][index % 10]
            nanos -= UInt64(old)
            bins[Self.bin(old)] -= 1
            if breachBits[word] & bit != 0 { breaches -= 1 }
        }
        samples[index / 100][index / 10 % 10][index % 10] = ns
        nanos += UInt64(ns)
        bins[Self.bin(ns)] += 1
        if work >= budget {
            breaches += 1
            breachBits[word] |= bit
        } else {
            breachBits[word] &= ~bit
        }
    }

    public func quantile(_ quantile: Quantile) -> BinRange? {
        guard count > 0 else { return nil }
        let rank = quantile.rank(count)
        var cumulative = 0
        for i in 0..<latencyBins {
            cumulative += Int(bins[i])
            if cumulative >= rank { return Self.range(i) }
        }
        return Self.range(latencyBins - 1)
    }

    /// The rank classification uses exact breach counts. Samples either
    /// side of the budget can fall in the same display bin.
    public func verdict(_ target: Int) -> BudgetVerdict {
        verdict(at: .p995, target: target)
    }

    public func verdict(at quantile: Quantile, target: Int) -> BudgetVerdict {
        guard count > 0 && count >= target else { return .warming(count: count, target: target) }
        return count - breaches < quantile.rank(count) ? .breach : .calm
    }

    public var mean: Duration? {
        guard count > 0 else { return nil }
        return .nanoseconds(nanos / UInt64(count))
    }

    public var max: Duration? {
        guard count > 0 else { return nil }
        var best: UInt32 = 0
        for i in 0..<count {
            let ns = samples[i / 100][i / 10 % 10][i % 10]
            if ns > best { best = ns }
        }
        return .nanoseconds(best)
    }

    public mutating func clear() {
        head = 0
        count = 0
        breaches = 0
        nanos = 0
        bins = .init(repeating: 0)
        breachBits = .init(repeating: 0)
    }

    private static func nanoseconds(_ work: Duration) -> UInt32 {
        guard work < .nanoseconds(UInt32.max) else { return .max }
        let parts = work.components
        return UInt32(parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000)
    }

    private static func bin(_ ns: UInt32) -> Int {
        if ns >= 65_000_000 { return 255 }
        return ns < 10_000_000 ? Int(ns / 50_000) : 200 + Int((ns - 10_000_000) / 1_000_000)
    }

    private static func range(_ i: Int) -> BinRange {
        if i < 200 {
            return .init(lower: .microseconds(50 * i), upperExclusive: .microseconds(50 * (i + 1)))
        }
        let ms = 10 + (i - 200)
        return .init(lower: .milliseconds(ms), upperExclusive: i == 255 ? nil : .milliseconds(ms + 1))
    }
}

/// Least-squares resident-memory slope over the most recent 24 samples.
public struct RssTrend: Sendable {
    private static let capacity = 24
    public let horizon: Duration
    public let minimumSpan: Duration
    public private(set) var count = 0
    public var isEmpty: Bool { count == 0 }
    private var points = InlineFour(repeating: Inline16<(Duration, UInt64)>(repeating: (.zero, 0)))
    private var head = 0

    private subscript(index: Int) -> (Duration, UInt64) {
        _read { yield points[index >> 4][index & 15] }
        _modify { yield &points[index >> 4][index & 15] }
    }

    public init(horizon: Duration = .seconds(30), minimumSpan: Duration = .seconds(2)) {
        self.horizon = max(horizon, .zero)
        self.minimumSpan = max(minimumSpan, .zero)
    }

    public mutating func push(_ elapsed: Duration, residentBytes: UInt64) {
        if count > 0 {
            let last = (head + count - 1) % Self.capacity
            guard elapsed >= self[last].0 else { return }
            if elapsed == self[last].0 {
                self[last].1 = residentBytes
                return
            }
        }
        while count > 0 && (count == Self.capacity || elapsed - self[head].0 > horizon) {
            head = (head + 1) % Self.capacity
            count -= 1
        }
        self[(head + count) % Self.capacity] = (elapsed, residentBytes)
        count += 1
    }

    public var bytesPerSecond: Double? {
        guard count >= 3 else { return nil }
        let (t0, y0) = self[head]
        let span = self[(head + count - 1) % Self.capacity].0 - t0
        guard span > .zero && span >= minimumSpan else { return nil }
        func offset(_ index: Int) -> (Double, Double) {
            let (t, y) = self[(head + index) % Self.capacity]
            // Subtract before conversion to preserve single-byte deltas
            // even when the counter exceeds Double's integer precision.
            return ((t - t0) / .seconds(1), y >= y0 ? Double(y - y0) : -Double(y0 - y))
        }
        var sumTime = 0.0, sumBytes = 0.0, constant = true
        for i in 0..<count {
            let (t, y) = offset(i)
            if y != 0 { constant = false }
            sumTime += t
            sumBytes += y
        }
        if constant { return 0 }
        let meanTime = sumTime / Double(count), meanBytes = sumBytes / Double(count)
        var xx = 0.0, xy = 0.0
        for i in 0..<count {
            let (t, y) = offset(i)
            xx += (t - meanTime) * (t - meanTime)
            xy += (t - meanTime) * (y - meanBytes)
        }
        guard xx.isFinite && xx > 0 && xy.isFinite else { return nil }
        let slope = xy / xx
        guard slope.isFinite else { return nil }
        return slope == 0 ? 0 : slope
    }

    public mutating func clear() {
        count = 0
        head = 0
    }
}

public struct CacheCounts: Sendable, Equatable, Codable {
    public var hits: UInt64
    public var misses: UInt64

    public init(hits: UInt64 = 0, misses: UInt64 = 0) {
        self.hits = hits
        self.misses = misses
    }

    public var total: UInt64 { Self.plus(hits, misses) }
    public var hitRate: Double? {
        guard hits != 0 || misses != 0 else { return nil }
        return Double(hits) / (Double(hits) + Double(misses))
    }

    public func saturatingAdd(_ rhs: Self) -> Self {
        .init(hits: Self.plus(hits, rhs.hits), misses: Self.plus(misses, rhs.misses))
    }

    public func saturatingSub(_ rhs: Self) -> Self {
        .init(hits: hits - min(hits, rhs.hits), misses: misses - min(misses, rhs.misses))
    }

    private static func plus(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let (value, overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : value
    }
}

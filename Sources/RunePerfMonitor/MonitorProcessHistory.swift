import struct RunePerf.RssTrend
import enum RunePerf.Procwatch
import class RunePerf.ProcessCountingAllocator

public let exportMemoryCapacity = 240

/// A difference of unsigned counters has a 65-bit signed range. Preserve
/// both extremes when an OS reports near-maximum resident memory.
public struct MonitorDelta: Sendable, Equatable, Comparable, ExpressibleByIntegerLiteral,
                            CustomStringConvertible {
    public let isNegative: Bool
    public let magnitude: UInt64

    public init(_ left: UInt64, minus right: UInt64) {
        isNegative = left < right
        magnitude = isNegative ? right - left : left - right
    }

    public init(integerLiteral value: Int64) {
        isNegative = value < 0
        magnitude = value.magnitude
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.isNegative != rhs.isNegative { return lhs.isNegative }
        return lhs.isNegative ? lhs.magnitude > rhs.magnitude : lhs.magnitude < rhs.magnitude
    }

    public var doubleValue: Double { isNegative ? -Double(magnitude) : Double(magnitude) }
    public var description: String { isNegative ? "-\(magnitude)" : String(magnitude) }
}

public struct MemorySample: Sendable, Equatable {
    public var at: Double
    public var usage: Usage
    public var heapLiveBytes: Int64?

    public init(at: Double, usage: Usage, heapLiveBytes: Int64? = nil) {
        self.at = at
        self.usage = usage
        self.heapLiveBytes = heapLiveBytes
    }

    /// Samples memory only. Linux and Android read procfs synchronously, so
    /// poll from the monitor worker instead of a frame callback.
    public static func read() -> Self {
        #if os(WASI)
        let usage = Usage()
        #else
        let usage = Procwatch.memoryUsage()
        #endif
        let heap = ProcessCountingAllocator.shared.liveBytes()
        return Self(at: monitorNow(), usage: usage, heapLiveBytes: heap)
    }
}

public struct RestReclaim: Sendable, Equatable {
    public var at: Double
    public var deltaBytes: MonitorDelta
    public init(at: Double, deltaBytes: MonitorDelta) {
        self.at = at
        self.deltaBytes = deltaBytes
    }
}

/// The rolling trend and panel use the latest 24 samples. The optional
/// export history keeps a separate longer window for incident reports.
public struct ProcessHistory: Sendable {
    private var recent = MonitorRing<MemorySample>(capacity: 24)
    private var recording: MonitorRing<MemorySample>?
    private var origin: Double?
    private var trend = RssTrend()
    public private(set) var lastRestReclaim: RestReclaim?

    public init() {}

    public var samples: some RandomAccessCollection<MemorySample> { recent }
    public var exportSamples: some RandomAccessCollection<MemorySample> {
        recording ?? MonitorRing<MemorySample>(capacity: 0)
    }
    public var exportSampleCount: Int { recording?.count ?? 0 }
    public var isExportHistoryAllocated: Bool { recording != nil }
    public var rssBytesPerSecond: Double? { trend.bytesPerSecond }
    public var lastRestRssDropBytes: MonitorDelta? { lastRestReclaim?.deltaBytes }

    public mutating func setExportRecording(_ enabled: Bool) {
        if enabled && recording == nil {
            recording = MonitorRing<MemorySample>(capacity: exportMemoryCapacity)
            recording?.reserveFull()
        } else if !enabled {
            releaseExportHistory()
        }
    }

    public mutating func releaseExportHistory() { recording = nil }

    public mutating func push(_ sample: MemorySample) {
        guard sample.at.isFinite else { return }
        if let latest = recent.last, latest.at > sample.at { return }
        if origin == nil { origin = sample.at }
        if recent.last?.at == sample.at {
            recent.replaceNewest(sample)
        } else {
            recent.push(sample)
        }
        if recording?.last?.at == sample.at {
            recording?.replaceNewest(sample)
        } else {
            recording?.push(sample)
        }
        if let origin, let rss = sample.usage.resident {
            trend.push(.nanoseconds(elapsedNanos(origin, sample.at)), residentBytes: rss)
        }
    }

    public mutating func recordRestReclaim(at: Double, beforeRss: UInt64, afterRss: UInt64) {
        lastRestReclaim = RestReclaim(at: at, deltaBytes: .init(beforeRss, minus: afterRss))
    }

    public mutating func clear() {
        recent.clear()
        recording?.clear()
        origin = nil
        trend.clear()
        lastRestReclaim = nil
    }
}

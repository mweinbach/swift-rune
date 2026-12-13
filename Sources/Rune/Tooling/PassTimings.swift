import Foundation

public struct FrameCacheCounts: Equatable, Sendable, Codable {
    public var memoHits: UInt32
    public var memoMisses: UInt32
    public var paintHits: UInt32
    public var paintMisses: UInt32

    public init(memoHits: UInt32 = 0, memoMisses: UInt32 = 0, paintHits: UInt32 = 0, paintMisses: UInt32 = 0) {
        self.memoHits = memoHits
        self.memoMisses = memoMisses
        self.paintHits = paintHits
        self.paintMisses = paintMisses
    }
}

private func milliseconds(_ value: Double) -> Double {
    value >= 0 && value.isFinite ? value : 0
}

private func roundedMilliseconds(_ value: Double) -> Double {
    let clean = milliseconds(value)
    return clean < Double.greatestFiniteMagnitude / 1000 ? (clean * 1000).rounded() / 1000 : clean
}

public struct RenderPassTiming: Equatable, Sendable {
    public let name: String
    public let cpuMs: Double
    public let gpuMs: Double?
    public let passCount: Int

    public init(name: String, cpuMs: Double, gpuMs: Double? = nil, passCount: Int) {
        self.name = name
        self.cpuMs = milliseconds(cpuMs)
        self.gpuMs = gpuMs.map(milliseconds)
        self.passCount = max(0, passCount)
    }

    public func toJSONValue() -> [String: Any] {
        [
            "name": name, "cpu_ms": roundedMilliseconds(cpuMs),
            "gpu_ms": gpuMs.map(roundedMilliseconds) as Any? ?? NSNull(), "pass_count": passCount,
        ]
    }
}

/// Frame-stage durations use the host clock. Only `timeS` follows the deterministic virtual clock.
public struct PassTimings: Equatable, Sendable {
    public var frameIndex: UInt64 = 0
    public var timeS: Double = 0
    public var updateMs: Double = 0
    public var layoutMs: Double = 0
    public var paintMs: Double = 0
    public var encodeMs: Double = 0
    public var gpuMs: Double?
    public var instanceCount: Int = 0
    public var extraPasses: Int = 0
    public var layerTargets: Int = 0
    public var layerBytes: UInt64 = 0
    public var layerAllocations: UInt64 = 0
    public var cacheCounts = FrameCacheCounts()
    public var settlePasses: Int = 0
    public var settled: Bool = false
    public var passes: [RenderPassTiming] = []

    public init() {}

    public var totalCpuMs: Double { milliseconds(updateMs) + milliseconds(encodeMs) }
    private var earlierHits: UInt32 = 0
    private var earlierMisses: UInt32 = 0
    public var cacheHits: UInt32 {
        UInt32(clamping: UInt64(cacheCounts.memoHits) + UInt64(cacheCounts.paintHits) + UInt64(earlierHits))
    }
    public var cacheMisses: UInt32 {
        UInt32(clamping: UInt64(cacheCounts.memoMisses) + UInt64(cacheCounts.paintMisses) + UInt64(earlierMisses))
    }

    /// Shutter durations and work counters cover every subframe. The final
    /// subframe supplies the scene, layer and live cache snapshots.
    mutating func mergeSample(_ sample: PassTimings) {
        func addGPU(_ a: Double?, _ b: Double?) -> Double? {
            guard let a else { return b }
            return a + (b ?? 0)
        }
        func sum<T: FixedWidthInteger>(_ a: T, _ b: T) -> T {
            let (value, overflow) = a.addingReportingOverflow(b)
            return overflow ? .max : value
        }
        updateMs += sample.updateMs
        layoutMs += sample.layoutMs
        paintMs += sample.paintMs
        encodeMs += sample.encodeMs
        gpuMs = addGPU(gpuMs, sample.gpuMs)
        instanceCount = sample.instanceCount
        extraPasses = sum(extraPasses, sample.extraPasses)
        layerTargets = sample.layerTargets
        layerBytes = sample.layerBytes
        layerAllocations = sum(layerAllocations, sample.layerAllocations)
        earlierHits = cacheHits
        earlierMisses = cacheMisses
        cacheCounts = sample.cacheCounts
        settlePasses = sum(settlePasses, sample.settlePasses)
        settled = settled && sample.settled
        for pass in sample.passes {
            if let i = passes.firstIndex(where: { $0.name == pass.name }) {
                let previous = passes[i]
                passes[i] = RenderPassTiming(name: previous.name, cpuMs: previous.cpuMs + pass.cpuMs,
                                             gpuMs: addGPU(previous.gpuMs, pass.gpuMs),
                                             passCount: sum(previous.passCount, pass.passCount))
            } else { passes.append(pass) }
        }
    }

    public func toJSONValue() -> [String: Any] {
        [
            "frame_index": frameIndex, "time_s": timeS.isFinite ? timeS : 0,
            "update_ms": roundedMilliseconds(updateMs), "layout_ms": roundedMilliseconds(layoutMs),
            "paint_ms": roundedMilliseconds(paintMs), "encode_ms": roundedMilliseconds(encodeMs),
            "total_cpu_ms": roundedMilliseconds(totalCpuMs),
            "gpu_ms": gpuMs.map(roundedMilliseconds) as Any? ?? NSNull(),
            "instance_count": instanceCount, "extra_passes": extraPasses,
            "layer_targets": layerTargets, "layer_bytes": layerBytes, "layer_allocations": layerAllocations,
            "cache_hits": cacheHits, "cache_misses": cacheMisses,
            "cache_counts": [
                "memo_hits": cacheCounts.memoHits, "memo_misses": cacheCounts.memoMisses,
                "paint_hits": cacheCounts.paintHits, "paint_misses": cacheCounts.paintMisses,
            ],
            "settle_passes": settlePasses, "settled": settled, "passes": passes.map { $0.toJSONValue() },
        ]
    }

    public func toJSON(pretty: Bool = false) -> String {
        Self.encode(toJSONValue(), pretty: pretty) ?? "{}"
    }

    /// Structured frame records, in traversal order, for embedding in another JSON document.
    public static func exportSeriesJSONValue(_ frames: [Self]) -> [[String: Any]] {
        frames.map { $0.toJSONValue() }
    }

    public static func exportSeriesJSON(_ frames: [Self], pretty: Bool = false) -> String {
        encode(exportSeriesJSONValue(frames), pretty: pretty) ?? "[]"
    }

    private static func encode(_ value: Any, pretty: Bool) -> String? {
        let options: JSONSerialization.WritingOptions = pretty ? [.sortedKeys, .prettyPrinted] : [.sortedKeys]
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: options) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Nested layout and paint spans count only once. Separate settle passes accumulate.
struct HeadlessStageSpan {
    private var depth = 0
    private var start: Double = 0
    private(set) var totalMs: Double = 0

    mutating func record(_ event: FrameStageEvent) {
        switch event.boundary {
        case .begin:
            if depth == 0 { start = event.at }
            depth += 1
        case .end:
            guard depth > 0 else { return }
            depth -= 1
            if depth == 0 { totalMs += milliseconds((event.at - start) * 1000) }
        }
    }
}

import Foundation
import Rune
import RunePerfMonitor

let demoAttribution = PerfAttribution(
    spans: [
        .init("scene.cull", durationUs: 420, stage: "view", sharePct: 29),
        .init("physics.step", durationUs: 610, stage: "runtime", sharePct: 42),
        .init("audio.mix", durationUs: 185, stage: "runtime", sharePct: 13),
    ],
    gauges: [
        .init("demo.mesh_cache", bytes: 18 << 20, detail: "GPU vertex/index staging"),
        .init("demo.texture_pool", bytes: 9 << 20, detail: "Decoded RGBA surfaces"),
        .init("demo.undo_ring", bytes: 768 << 10, detail: "Bounded edit history"),
    ])

/// Stable data for the named screenshot scenes. The interactive demo instead
/// feeds the panel with frame observations and a shared process sampler.
func demoSeededSnapshot() -> PanelSnapshot {
    let rolling = BinMetrics(lowerMs: 4.1, upperExclusiveMs: 4.15)
    var frames = [FramePoint]()
    for i: UInt64 in 0..<120 {
        let wave = sin(Double(i) * 0.27) * 1.1 + 2.4
        let spike = i == 42 || i == 96 ? 4.2 : 0
        frames.append(FramePoint(seq: i + 1, atMs: Double(i) * 8.33, workMs: max(wave + spike, 0.8),
                                 inputToFrameMs: i % 9 == 0 ? 2.1 : nil,
                                 uiAllocBytes: 8_192 + ((i * 1_931) % 32_768), rollingP995: rolling))
    }
    let meanStages = StageBreakdown(groupMs: [("host", 0.92), ("view", 0.54), ("layout", 0.48), ("text", 0.36),
                                              ("paint", 0.41), ("encodeSubmit", 0.29), ("pacing", 0), ("other", 0.04)])
    let spike = FrameDetail(
        point: .init(seq: 97, atMs: 800, workMs: 7.4, inputToFrameMs: 3.8, uiAllocBytes: 42_000,
                     rollingP995: rolling),
        stages: .init(groupMs: [("host", 2.9), ("view", 1.2), ("layout", 1.4), ("text", 0.7),
                                ("paint", 0.8), ("encodeSubmit", 0.4), ("pacing", 0), ("other", 0)]))
    let latency = LatencyMetrics(count: 240, minimumSamples: 200, budgetMs: 5, breaches: 2, verdict: .calm,
                                 p50: .init(lowerMs: 2.35, upperExclusiveMs: 2.40),
                                 p95: .init(lowerMs: 3.45, upperExclusiveMs: 3.50),
                                 p99: .init(lowerMs: 3.95, upperExclusiveMs: 4.00),
                                 p995: rolling, meanMs: 2.85, maxMs: 7.4)
    let caches = CacheMetrics(memo: .init(hits: 912, misses: 48), paint: .init(hits: 880, misses: 32),
                              app: .init(hits: 410, misses: 14))
    let window = WindowMetrics(revision: 1, readiness: .ready, activity: .active(drawnHz: 120), latency: latency,
                               ceilMs: 8, meanAllocBytes: 18_432, inputToFrameP95Ms: 2.4, latestInputMs: 2.1,
                               eligibleStageFrames: 240, meanStages: meanStages, heldPeak: spike,
                               worst: spike, caches: caches, frames: frames, drawnFrameCount: frames.count)
    var samples = [MemoryPoint]()
    for i: UInt64 in 0..<18 {
        let base = (112 << 20) + i * (512 << 10)
        let heap = Int64(64 << 20) + Int64(i) * (256 << 10)
        samples.append(.init(atMs: Double(i) * 1_000, residentBytes: base + (14 << 20),
                             residentPeakBytes: 138 << 20, privateCommitBytes: base + (18 << 20),
                             anonymousResidentBytes: base, heapLiveBytes: heap))
    }
    let process = ProcessMetrics(revision: 1, status: .available, samples: samples,
                                 rssSlopeBytesPerSec: 120_000, lastRestReclaimAtMs: 9_000,
                                 lastRestDropBytes: 6_291_456)
    return PanelSnapshot(window: window, process: process)
}

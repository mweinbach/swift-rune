import Foundation

/// The render thread supplies a measured interval only if a backend has a
/// supported, nonblocking timestamp API. Damage and work remain observable
/// independently of driver timestamp support.
protocol FrameGpuRenderer: AnyObject, FrameUploadStatistics {
    var frameGpuTelemetry: WindowGpuTelemetry? { get set }
    var hasGpuTimer: Bool { get }
    func beginGpuTimer(frameSeq: UInt64, deferEndToPostPass: Bool) -> Bool
    func pollGpuTimer() -> CompletedTimestamps
    func abortGpuTimer()
    func releaseGpuTimer()
    func resetFrameDrawStats()
    func noteExtraDrawPass(passes: UInt32, draws: UInt32)
    func takeFrameDrawStats() -> FrameDrawStats
    func presentedDamageRects() -> [SIMD4<UInt32>]?
    var windowGpuTimer: GpuTimestampRing? { get }
}

extension FrameGpuRenderer {
    func readGpuTimes(_ mode: TimerPollMode) -> CompletedTimestamps {
        switch mode {
        case .harvestSignalsOnly:
            windowGpuTimer?.pollCompleted() ?? CompletedTimestamps()
        case .pollDevice:
            pollGpuTimer()
        }
    }
}

/// DX12 submission already polls the device. Request another poll only
/// when all query slots are occupied and no new timestamp can be issued.
func postFrameTimerPollMode(backend: GpuBackend, hasIdleSlot: Bool) -> TimerPollMode {
    backend == .dx12 && hasIdleSlot ? .harvestSignalsOnly : .pollDevice
}

/// Keeps the cumulative producer separate from per-attempt state. A completed
/// timestamp can arrive several frames after the frame whose work it measured.
final class WindowGpuTelemetry {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var nextProducer: UInt64 = 1

    private(set) var damage: DamageFastPathSnapshot
    private(set) var lastGateEpoch: UInt64?
    private var lastMeta: GpuMeta?
    private var pendingMeta: GpuMeta?
    private var pendingTimes: [CompletedGpuTime] = []
    private var size: (UInt32, UInt32) = (0, 0)
    private var seq: UInt64?
    private var forcedWhole: String?
    var wholeReason: String?
    var syntheticPresent = false

    init() {
        let id = Self.lock.withLock {
            defer { Self.nextProducer &+= 1 }
            return Self.nextProducer
        }
        damage = DamageFastPathSnapshot(producerId: id)
    }

    func invalidateGpuMeta() {
        lastMeta = nil
        pendingMeta = nil
    }

    func clearPending() {
        pendingMeta = nil
        pendingTimes.removeAll(keepingCapacity: true)
        seq = nil
        wholeReason = nil
        syntheticPresent = false
        forcedWhole = nil
    }

    func pushGpuTime(_ sample: CompletedGpuTime) {
        if pendingTimes.count == 8 { pendingTimes.removeFirst() }
        pendingTimes.append(sample)
    }

    func takePendingGpuTimes() -> [CompletedGpuTime] {
        defer { pendingTimes.removeAll(keepingCapacity: true) }
        return pendingTimes
    }

    private func poll(_ renderer: any FrameGpuRenderer, mode: TimerPollMode) {
        for sample in renderer.readGpuTimes(mode) {
            pushGpuTime(CompletedGpuTime(seq: sample.frameSeq, gpuUs: sample.gpuUs))
        }
    }

    func begin(
        renderer: any FrameGpuRenderer, target: (epoch: UInt64, seq: UInt64), meta: GpuMeta,
        size: (UInt32, UInt32), forcedWhole: String?, postPasses: Bool
    ) {
        if target.epoch != lastGateEpoch {
            // Late callbacks belong to the gate that requested their queries.
            if renderer.hasGpuTimer { renderer.releaseGpuTimer() }
            clearPending()
            invalidateGpuMeta()
            lastGateEpoch = target.epoch
        }
        self.size = size
        self.seq = target.seq
        self.forcedWhole = forcedWhole
        wholeReason = nil
        syntheticPresent = false
        pendingMeta = meta != lastMeta ? meta : nil
        poll(renderer, mode: .harvestSignalsOnly)
        renderer.resetFrameDrawStats()
        if renderer.beginGpuTimer(frameSeq: target.seq, deferEndToPostPass: postPasses) {
            renderer.windowGpuTimer?.holdForWindowSubmit()
        }
    }

    func abort(_ renderer: any FrameGpuRenderer) {
        renderer.abortGpuTimer()
        _ = renderer.takeFrameDrawStats()
        pendingMeta = nil
        seq = nil
    }

    /// Host damage is in pixel XYWH. Damage arithmetic uses saturated LTRB.
    private func work(_ renderer: any FrameGpuRenderer) -> FrameGpuStats {
        let measured = renderer.takeFrameDrawStats()
        let why: String?
        let pct: UInt8
        if forcedWhole == nil, let rects = renderer.presentedDamageRects() {
            let edges = rects.map { r -> SIMD4<Int32> in
                SIMD4(Int32(clamping: r.x), Int32(clamping: r.y),
                      Int32(clamping: UInt64(r.x) + UInt64(r.z)),
                      Int32(clamping: UInt64(r.y) + UInt64(r.w)))
            }
            why = nil
            pct = syntheticPresent && wholeReason == nil ? 0 : damageAreaPct(edges, size: size)
        } else {
            why = forcedWhole ?? wholeReason ?? "whole"
            pct = 100
        }
        damage.recordFrame(damagePct: pct, wholeWhy: why)
        return FrameGpuStats(drawCalls: measured.drawCalls, renderPasses: measured.renderPasses,
                             damagePct: pct, wholeWhy: why)
    }

    func deliver<State>(_ renderer: any FrameGpuRenderer, reports: FrameReports<State>) {
        guard let target = reports.obsFastPathTarget else {
            abort(renderer)
            if renderer.hasGpuTimer { renderer.releaseGpuTimer() }
            clearPending()
            return
        }
        guard target.epoch == lastGateEpoch, target.seq == seq else {
            abort(renderer)
            clearPending()
            return
        }
        var stats = work(renderer)
        // FrameRedraw has ended its stage scope. Keep polling and query
        // publication out of the measured encode and present interval.
        renderer.windowGpuTimer?.finishWindowSubmit()
        let backend = GpuBackend(rawValue: (pendingMeta ?? lastMeta)?.backend.lowercased() ?? "") ?? .auto
        let mode = postFrameTimerPollMode(backend: backend, hasIdleSlot: renderer.windowGpuTimer?.hasIdleSlot == true)
        poll(renderer, mode: mode)
        let meta = pendingMeta
        pendingMeta = nil
        seq = nil
        let completed = takePendingGpuTimes()
        if let meta {
            lastMeta = meta
            reports.deliverGpuMeta(meta)
        }
        for item in completed {
            if item.seq == target.seq { stats.gpuUs = item.gpuUs }
            else { reports.deliverGpuTime(item) }
        }
        reports.setGpuStats(stats)
    }
}

extension FrameGpuRenderer {
    /// Idle turns can disable an observation gate without another draw.
    /// Bind a GL context only if there is an actual timer to destroy.
    func releaseTimerIfUnobserved(
        _ observed: @autoclosure () -> Bool, acquire: () -> Bool = { true }
    ) {
        guard hasGpuTimer, !observed(), acquire() else { return }
        releaseGpuTimer()
        frameGpuTelemetry?.clearPending()
    }

    func beginFrameTelemetry(
        _ timing: (any WindowFrameTiming)?, width: Int, height: Int, forcedWhole: String? = nil,
        postPasses: Bool = false, meta: @autoclosure () -> GpuMeta
    ) {
        guard let timing, let target = timing.gpuObservationTarget else {
            if hasGpuTimer { releaseGpuTimer() }
            frameGpuTelemetry?.clearPending()
            return
        }
        let ledger = frameGpuTelemetry ?? WindowGpuTelemetry()
        frameGpuTelemetry = ledger
        timing.measuredRenderer = self
        ledger.begin(renderer: self, target: target, meta: meta(),
                     size: (UInt32(clamping: width), UInt32(clamping: height)),
                     forcedWhole: forcedWhole, postPasses: postPasses)
    }
}

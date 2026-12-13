import Testing
@testable import Rune

@MainActor
@Suite("Window GPU measurements", .serialized)
struct WindowGpuTelemetryTests {
    @Test func dx12DrivesAnotherPollOnlyWhenFull() {
        #expect(postFrameTimerPollMode(backend: .dx12, hasIdleSlot: true) == .harvestSignalsOnly)
        #expect(postFrameTimerPollMode(backend: .dx12, hasIdleSlot: false) == .pollDevice)
        for backend: GpuBackend in [.gl, .metal, .vulkan, .webGpu] {
            #expect(postFrameTimerPollMode(backend: backend, hasIdleSlot: true) == .pollDevice)
        }
    }

    private final class Device: FrameGpuRenderer {
        var frameGpuTelemetry: WindowGpuTelemetry?
        var hasGpuTimer = false
        var rects: [SIMD4<UInt32>]?
        var completed = CompletedTimestamps()
        var seq: UInt64?
        var stats = FrameDrawStats()
        var releases = 0
        var aborted = 0
        var polls = 0
        var windowGpuTimer: GpuTimestampRing?

        func beginGpuTimer(frameSeq: UInt64, deferEndToPostPass: Bool) -> Bool {
            seq = frameSeq
            hasGpuTimer = true
            if windowGpuTimer == nil { windowGpuTimer = GpuTimestampRing() }
            return windowGpuTimer?.armFrame(frameSeq) != nil
        }
        func takeFrameDrawStats() -> FrameDrawStats {
            defer { stats = FrameDrawStats() }
            return stats
        }
        func resetFrameDrawStats() { stats = FrameDrawStats() }
        func pollGpuTimer() -> CompletedTimestamps {
            polls += 1
            if let timer = windowGpuTimer {
                for item in timer.pollCompleted() { completed.push(item) }
            }
            defer { completed = CompletedTimestamps() }
            return completed
        }
        func abortGpuTimer() {
            aborted += 1
            windowGpuTimer?.abortActive()
        }
        func releaseGpuTimer() {
            releases += 1
            hasGpuTimer = false
            windowGpuTimer = nil
            completed = .init()
        }
        func noteExtraDrawPass(passes: UInt32, draws: UInt32) {
            stats = FrameDrawStats(drawCalls: UInt16(clamping: draws), renderPasses: UInt8(clamping: passes))
        }
        func uploadFastPathSnapshot() -> UploadFastPathSnapshot? { nil }
        func presentedDamageRects() -> [SIMD4<UInt32>]? { rects }
    }

    @Test func syntheticPresentationRecordsZeroPixelsButRetainsRealOnePixelDamage() throws {
        let gate = FrameGate(true)
        var events: [FrameObservation] = []
        let reports = FrameReports<Void>(observation: ObservationSlot(gate: gate) { events.append($0) })
        let runtime = Runtime(state: (), viewport: Vec2(5, 5)) { _, _ in el().sizeFull().bg(.white) }
        let device = Device()
        device.rects = [SIMD4(0, 0, 1, 1)]
        let meta = GpuMeta(adapterName: "Fixture", backend: "gl", frameLatency: 2)
        for synthetic in [true, false] {
            let attempt = try #require(FrameRedraw(reports, runtime: runtime))
            defer { attempt.end() }
            device.beginFrameTelemetry(attempt, width: 5, height: 5, forcedWhole: nil, meta: meta)
            #expect(device.frameGpuTelemetry?.syntheticPresent == false)
            device.frameGpuTelemetry?.syntheticPresent = synthetic
            attempt.finish(runtime, renderer: device)
            reports.record(.init())
            guard case .encoded(let frame) = events.last else { Issue.record("No encoding report"); return }
            #expect(frame.gpuStats?.damagePct == (synthetic ? 0 : 4))
            #expect(device.rects == [SIMD4(0, 0, 1, 1)])
        }
    }

    @Test func timingReportsAttachToTheirOwnFramesAndGateEpochs() throws {
        let gate = FrameGate(true)
        var events: [FrameObservation] = []
        let reports = FrameReports<Void>(observation: ObservationSlot(gate: gate) { events.append($0) })
        let runtime = Runtime(state: (), viewport: Vec2(40, 20)) { _, _ in el().sizeFull().bg(.white) }
        let device = Device()
        let meta = GpuMeta(adapterName: "Fixture", backend: "gl", frameLatency: 2)
        func submit(_ own: UInt32?, forced: String? = nil, changed: Bool = false) throws {
            let attempt = try #require(FrameRedraw(reports, runtime: runtime))
            defer { attempt.end() }
            var metadata = meta
            if changed { metadata.presentMode = "Immediate" }
            device.beginFrameTelemetry(attempt, width: 80, height: 40, forcedWhole: forced, meta: metadata)
            if let own, let seq = device.seq { device.completed.push(.init(frameSeq: seq, gpuUs: own)) }
            device.noteExtraDrawPass(passes: 2, draws: 7)
            attempt.finish(runtime, renderer: device)
            reports.record(.init())
        }
        try submit(nil, forced: "glyph atlas")
        #expect(events.first == .gpuMeta(meta))
        guard case .encoded(let frame) = events.last else { Issue.record("No encoded frame"); return }
        #expect(frame.gpuStats == .init(drawCalls: 7, renderPasses: 2, damagePct: 100, wholeWhy: "glyph atlas"))
        events.removeAll()
        device.rects = [SIMD4(0, 0, 20, 40)]
        device.completed.push(.init(frameSeq: 0, gpuUs: 800))
        try submit(600)
        #expect(events.first == .gpuTime(.init(seq: 0, gpuUs: 800)))
        guard case .encoded(let next) = events.last, case .fastPaths(let fast) = events.dropLast().last else {
            Issue.record("Missing frame timing or fast paths")
            return
        }
        #expect(next.gpuStats == .init(gpuUs: 600, drawCalls: 7, renderPasses: 2, damagePct: 25))
        let damage = try #require(fast.damage)
        #expect(damage.totalFrames == 2 && damage.partialFrames == 1)
        #expect(damage.wholeReasons.glyphAtlas == 1 && damage.damagePctSum == 125)
        #expect(fast.seq == next.seq && damage.producerId != 0)
        events.removeAll()
        device.rects = []
        try submit(nil, changed: true)
        guard case .gpuMeta(let changed) = events.first else { Issue.record("Metadata not refreshed"); return }
        #expect(changed.presentMode == "Immediate")
        device.completed.push(.init(frameSeq: 2, gpuUs: 71))
        events.removeAll()
        gate.setEnabled(false)
        device.beginFrameTelemetry(nil, width: 80, height: 40, meta: meta)
        #expect(!device.hasGpuTimer && device.releases == 1)
        gate.setEnabled(true)
        try submit(nil)
        #expect(events.first == .gpuMeta(meta))
        #expect(!events.contains(.gpuTime(.init(seq: 2, gpuUs: 71))))
        guard case .encoded(let clean) = events.last else { Issue.record("Missing clean frame"); return }
        #expect(clean.gpuStats?.damagePct == 0 && clean.gpuStats?.wholeWhy == nil)
    }

    @Test func failedSubmissionDoesNotPublishStats() throws {
        let gate = FrameGate(true)
        var events: [FrameObservation] = []
        let reports = FrameReports<Void>(observation: ObservationSlot(gate: gate) { events.append($0) })
        let runtime = Runtime(state: (), viewport: Vec2(32, 32)) { _, _ in el().sizeFull() }
        let attempt = try #require(FrameRedraw(reports, runtime: runtime))
        let renderer = Device()
        renderer.beginFrameTelemetry(attempt, width: 32, height: 32, meta: .init())
        attempt.skipped(.timeout)
        attempt.end()
        #expect(renderer.aborted == 1)
        #expect(renderer.frameGpuTelemetry?.damage.totalFrames == 0)
        guard case .encoded(let frame) = events.last else { Issue.record("Missing skipped frame"); return }
        #expect(frame.gpuStats == nil && frame.skipped == .timeout)
    }

    @Test func readyTimestampIsHeldUntilSubmissionAndTheIdleGateReleasesIt() throws {
        let gate = FrameGate(true)
        var events = [FrameObservation]()
        let reports = FrameReports<Void>(observation: ObservationSlot(gate: gate) { events.append($0) })
        let runtime = Runtime(state: (), viewport: Vec2(8, 8)) { _, _ in el().sizeFull() }
        let device = Device()
        let meta = GpuMeta(adapterName: "Fixture", backend: "gl", frameLatency: 2)
        do {
            let missed = try #require(FrameRedraw(reports, runtime: runtime))
            device.beginFrameTelemetry(missed, width: 8, height: 8, meta: meta)
            let ring = try #require(device.windowGpuTimer)
            let ticket = try #require(ring.onSubmitted(deferResolve: false))
            ring.complete(ticket, gpuUs: 191)
            #expect(ring.pollCompleted().isEmpty)
            missed.end()
            #expect(ring.pollCompleted().isEmpty)
            #expect(device.aborted == 1 && device.polls == 0)
        }
        do {
            let presented = try #require(FrameRedraw(reports, runtime: runtime))
            defer { presented.end() }
            device.beginFrameTelemetry(presented, width: 8, height: 8, meta: meta)
            let ring = try #require(device.windowGpuTimer)
            let ticket = try #require(ring.onSubmitted(deferResolve: true))
            ring.complete(ticket, gpuUs: 309)
            #expect(ring.pollCompleted().isEmpty)
            #expect(device.polls == 0)
            presented.finish(runtime, renderer: device)
            #expect(device.polls == 1)
            reports.record(.init())
        }
        guard case .encoded(let frame) = events.last else {
            Issue.record("No encoded frame was reported")
            return
        }
        #expect(frame.gpuStats?.gpuUs == 309)
        #expect(!events.contains(.gpuTime(.init(seq: 0, gpuUs: 191))))

        var acquisitions = 0
        device.releaseTimerIfUnobserved(reports.obsFastPathTarget != nil) { acquisitions += 1; return true }
        #expect(device.hasGpuTimer && acquisitions == 0)
        gate.setEnabled(false)
        device.releaseTimerIfUnobserved(reports.obsFastPathTarget != nil) { acquisitions += 1; return false }
        #expect(device.hasGpuTimer && acquisitions == 1)
        device.releaseTimerIfUnobserved(reports.obsFastPathTarget != nil) { acquisitions += 1; return true }
        device.releaseTimerIfUnobserved(false) { acquisitions += 1; return true }
        #expect(!device.hasGpuTimer && acquisitions == 2 && device.releases == 1)
    }

    @Test func signalHarvestDoesNotInvokeTheDevice() {
        let device = Device()
        #expect(device.readGpuTimes(.harvestSignalsOnly).isEmpty)
        #expect(device.polls == 0)
        #expect(device.readGpuTimes(.pollDevice).isEmpty)
        #expect(device.polls == 1)
    }

    #if canImport(CRuneOffscreenGL) || canImport(Metal)
    @Test func offscreenTimerCanHarvestWithoutAllocatingOrSubmitting() throws {
        let renderer = try OffscreenGPURenderer()
        #expect(!renderer.hasGpuTimer && renderer.gpuTimerHasIdleSlot)
        #expect(renderer.pollGpuTimerWithMode(.harvestSignalsOnly).isEmpty)
        #expect(!renderer.hasGpuTimer)
        guard renderer.beginGpuTimer(frameSeq: 1) else { return }
        #expect(renderer.gpuTimerHasIdleSlot)
        #expect(renderer.pollGpuTimerWithMode(.harvestSignalsOnly).isEmpty)
        renderer.abortGpuTimer()
        renderer.releaseGpuTimer()
        #expect(!renderer.hasGpuTimer && renderer.gpuTimerHasIdleSlot)
    }
    #endif

    @Test func boundedPendingSamplesKeepTheLatestEight() {
        let ledger = WindowGpuTelemetry()
        for i in 0..<12 { ledger.pushGpuTime(.init(seq: UInt64(i), gpuUs: UInt32(i))) }
        let drain = ledger.takePendingGpuTimes()
        #expect(drain.map(\.seq) == [4, 5, 6, 7, 8, 9, 10, 11])
        #expect(ledger.takePendingGpuTimes().isEmpty)
    }
}

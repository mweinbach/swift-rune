import Foundation

/// A single-owner presentation engine. The inline host drives it explicitly.
/// A threaded host constructs its own instance on the worker and publishes only
/// immutable snapshots, target versions and history deltas across the boundary.
public final class InlinePresenter {
    public let config: PresenterConfig
    private let measureCPU: Bool
    private var seq = Seq()
    public private(set) var state = PresentState.uninitialized
    private var scene: CommittedScene
    private var history: PresentedFrameRing
    private var deltas: [RingDelta]?
    private var inFlight: [(id: FrameId, resources: [ResourceFence])] = []
    private var fences = FenceTracker()
    private var nextFrameId: FrameId = 1
    private var nextTarget: Double?
    public private(set) var stats = PresentCadenceStats()
    private var feedback: [PresenterFeedback] = []
    private var released = ReleasedFenceQueue()

    public init(config: PresenterConfig = PresenterConfig(), viewport: PresentRect, dpiScale: Float,
                measureCPU: Bool = false) {
        self.config = config
        self.measureCPU = measureCPU
        scene = CommittedScene(viewport: viewport, dpiScale: dpiScale, snapPolicy: config.snapPolicy,
                               prefetchRefillS: config.prefetchRefillS)
        history = PresentedFrameRing(capacity: config.safeHistoryCapacity,
                                     maxExtrapolationS: config.safeMaxExtrapolationS,
                                     maxConfirmLagS: config.safeMaxConfirmLagS)
        inFlight.reserveCapacity(config.safeMaxInFlightGpuFrames)
    }

    public static func withCpuTiming(config: PresenterConfig = PresenterConfig(),
                                     viewport: PresentRect, dpiScale: Float) -> InlinePresenter {
        InlinePresenter(config: config, viewport: viewport, dpiScale: dpiScale, measureCPU: true)
    }

    public var nextWakeTime: Double? { state.nextWake?.atS }
    public var isIdle: Bool { state.isIdle }
    public var latestFrame: PresentedFrame? { history.latest }
    public var historyLen: Int { history.count }
    public var activeFenceCount: Int { fences.activeCount }
    public var hasFenceBackpressure: Bool { released.hasBackpressure }
    public var pendingReleasedFenceCount: Int { released.pendingCount }

    public func frame(_ id: FrameId) -> PresentedFrame? { history.get(id) }
    public func frameStatus(_ id: FrameId) -> FrameStatus? { history.statusOf(id) }
    public func frameTiming(_ id: FrameId) -> PresenterFrameTiming? { history.timingOf(id) }
    public func recordGpuMs(_ ms: Double) { stats.recordGpuMs(ms) }

    public func snapshotAt(nextSeq: UInt64, nowS: Double) -> SceneSnapshot {
        scene.snapshotAt(nextSeq: nextSeq, nowS: nowS)
    }

    public func hitTest(_ query: HitQuery) -> HitOutcome { history.hitTest(query, targets: scene.targets) }

    func selectFrameForQuery(_ query: HitQuery) throws(HitRejectReason)
        -> (PresentedFrame, HitTimestampTrust, TargetRegistry) {
        let (frame, trust) = try history.selectFrameForQuery(query)
        return (frame, trust, scene.targets)
    }

    var targets: TargetRegistry { scene.targets }
    var targetsGen: UInt64 { scene.targetsGen }
    func fenceRefCount(_ fence: ResourceFence) -> UInt32 { fences.refCount(fence) }
    func enableRingDeltas() { if deltas == nil { deltas = [] } }
    func drainRingDeltas() -> [RingDelta] {
        guard let output = deltas else { return [] }
        deltas = []
        return output
    }

    private func monotonicTime(_ now: Double) -> Double {
        guard let last = stats.lastSampleTimeS else { return now.isFinite ? now : 0 }
        return now.isFinite ? max(last, now) : last
    }

    @discardableResult
    public func applySnapshot(_ snapshot: SceneSnapshot, nowS: Double) -> PresentedFrame? {
        guard state.acceptsSnapshot(surfaceGen: snapshot.surfaceGen, deviceGen: snapshot.deviceGen) else { return nil }
        let now = monotonicTime(nowS)
        var released: [ResourceFence] = []
        let result = scene.installSnapshotWithReports(snapshot, nowS: now, fences: &fences, released: &released)
        stats.snapshotsApplied = presentAdding(stats.snapshotsApplied)
        if state.needsSnapshot { stats.snapshotRecoveries = presentAdding(stats.snapshotRecoveries) }
        recordSceneResult(result, released: released)
        let event = PresentEvent.applySnapshot(snapshotGen: snapshot.sceneGen, surfaceGen: snapshot.surfaceGen,
                                               deviceGen: snapshot.deviceGen, nextSeq: snapshot.nextSeq,
                                               hasMotion: scene.hasActiveMotion(now), nowS: now,
                                               intervalS: config.safeIntervalS)
        return stepAndEmit(event, emitNow: true)
    }

    @discardableResult
    public func applyPatch(_ patch: ScenePatch, nowS: Double) throws(PatchApplyError) -> PresentedFrame? {
        try applyPatch(patch, nowS: nowS, emitNow: true)
    }

    @discardableResult
    func applyPatch(_ patch: ScenePatch, nowS: Double, emitNow: Bool) throws(PatchApplyError) -> PresentedFrame? {
        let now = monotonicTime(nowS)
        func event(motion: Bool) -> PresentEvent {
            .applyPatch(seqStart: patch.seq, seqEnd: patch.endSeq, nextSceneGen: patch.sceneGen,
                        surfaceGen: patch.surfaceGen, deviceGen: patch.deviceGen, hasMotion: motion,
                        nowS: now, intervalS: config.safeIntervalS)
        }
        do {
            try state.checkPatch(seqStart: patch.seq, seqEnd: patch.endSeq, surfaceGen: patch.surfaceGen,
                                 deviceGen: patch.deviceGen)
        } catch {
            stepAndRun(event(motion: false))
            throw error
        }
        var released: [ResourceFence] = []
        let result = scene.applyPatch(patch, nowS: now, fences: &fences, released: &released)
        stats.patchesApplied = presentAdding(stats.patchesApplied)
        stats.coalescedPropertyUpdates = presentAdding(stats.coalescedPropertyUpdates, result.coalescedUpdates)
        recordSceneResult(result, released: released)
        return stepAndEmit(event(motion: scene.hasActiveMotion(now)), emitNow: emitNow)
    }

    @discardableResult
    public func applyPatchBatch(_ patches: some Sequence<(ScenePatch, Double)>) throws(PatchApplyError)
        -> PresentedFrame? {
        var last: Double?
        for (patch, time) in patches {
            try applyPatch(patch, nowS: time, emitNow: false)
            last = time
        }
        return last.flatMap(flushDeferredFrame)
    }

    func flushDeferredFrame(_ nowS: Double) -> PresentedFrame? {
        guard state.isIdle || state.isAnimating else { return nil }
        let frame = sampleAndRecord(monotonicTime(nowS))
        state.recordEmittedFrame(frame.frameId)
        settleIfStationary(frame)
        return frame
    }

    public func stepIfDue(_ nowS: Double) -> PresentedFrame? { sampleAt(nowS) }

    public func sampleAt(_ nowS: Double) -> PresentedFrame? {
        guard let (attempt, due) = state.nextWake, nowS.isFinite, nowS + 1e-9 >= due else { return nil }
        return tick(attempt, nowS: nowS)
    }

    func tick(_ attempt: AttemptToken, nowS: Double) -> PresentedFrame? {
        guard let wake = state.nextWake, wake.attempt == attempt, nowS.isFinite else { return nil }
        let time = monotonicTime(nowS), interval = config.safeIntervalS
        stats.wakeups = presentAdding(stats.wakeups)
        if time > wake.atS + interval * 0.5 { stats.missedDeadlines = presentAdding(stats.missedDeadlines) }
        let frame = sampleAndRecord(time)
        stepAndRun(.tick(attempt: attempt, nowS: time, frameId: frame.frameId,
                         stillMoving: frame.hasActiveMotion, intervalS: interval))
        return frame
    }

    /// Advance deterministically through due display times, then jump directly
    /// to the destination if a long pause exhausted the catch-up budget.
    @discardableResult
    public func advanceTo(_ nowS: Double) -> [PresentedFrame] {
        guard nowS.isFinite else { return [] }
        let target = monotonicTime(nowS)
        var frames: [PresentedFrame] = []
        for _ in 0..<max(1, config.maxCatchupTicks) {
            guard let (token, due) = state.nextWake, due <= target + 1e-9 else { return frames }
            if let frame = tick(token, nowS: due) { frames.append(frame) }
        }
        if let (token, due) = state.nextWake, due <= target + 1e-9, let frame = tick(token, nowS: target) {
            frames.append(frame)
        }
        return frames
    }

    public func notifyChannelOverflow() { stepAndRun(.channelOverflow) }
    public func notifySurfaceChanged(_ generation: SurfaceGeneration) {
        stepAndRun(.surfaceChanged(surfaceGen: generation))
    }
    public func notifyDeviceLost(_ generation: DeviceGeneration) { stepAndRun(.deviceLost(deviceGen: generation)) }
    public func shutdown() { stepAndRun(.shutdown) }

    public func setNextTargetPresentS(_ target: Double) {
        if target.isFinite { nextTarget = target }
    }

    @discardableResult
    public func setFrameTargetPresent(_ frameId: FrameId, targetPresentS: Double) -> Bool {
        guard history.setTargetPresent(frameId, targetPresentS: targetPresentS) else { return false }
        deltas?.append(.setTargetPresent(frameId: frameId, targetPresentS: targetPresentS))
        return true
    }

    @discardableResult
    public func recordFrameEncodedTarget(_ frameId: FrameId, encoded: FrameEncoded, epoch: Double) -> Bool {
        guard let target = encoded.presentsAt else { return false }
        return setFrameTargetPresent(frameId, targetPresentS: max(0, target - epoch))
    }

    @discardableResult
    public func recordPlatformPresent(_ frameId: FrameId, presented: FramePresented, epoch: Double) -> Bool {
        guard let actual = presented.presentedAt else { return false }
        return confirmPresented(frameId, actualPresentS: max(0, actual - epoch))
    }

    @discardableResult
    public func confirmPresented(_ frameId: FrameId, actualPresentS: Double) -> Bool {
        let event = PresentEvent.presentConfirmed(frameId: frameId, actualPresentS: actualPresentS)
        var confirmed = false
        for effect in stepPresent(&seq, state: &state, event: event) {
            if case let .recordConfirmed(id, actual) = effect {
                guard history.confirm(id, actualPresentS: actual) else { continue }
                deltas?.append(.confirm(frameId: id, actualPresentS: actual))
                stats.confirmedFrames = presentAdding(stats.confirmedFrames)
                if id.rawValue > 0 { retireGpuFrame(FrameId(id.rawValue - 1)) }
                confirmed = true
            } else { run(effect) }
        }
        return confirmed
    }

    @discardableResult
    public func markDiscarded(_ frameId: FrameId) -> Bool {
        var discarded = false
        for effect in stepPresent(&seq, state: &state, event: .presentDiscarded(frameId: frameId)) {
            if case let .recordDiscarded(id) = effect {
                guard history.discard(id) else { continue }
                deltas?.append(.discard(frameId: id))
                stats.discardedFrames = presentAdding(stats.discardedFrames)
                if let i = inFlight.firstIndex(where: { $0.id == id }) {
                    var released: [ResourceFence] = []
                    fences.unpinMany(inFlight.remove(at: i).resources, released: &released)
                    recordReleasedFences(released)
                }
                discarded = true
            } else { run(effect) }
        }
        return discarded
    }

    public func retireGpuFrame(_ id: FrameId) {
        var released: [ResourceFence] = []
        while let first = inFlight.first, first.id <= id {
            fences.unpinMany(inFlight.removeFirst().resources, released: &released)
        }
        recordReleasedFences(released)
    }

    public func drainFeedback() -> [PresenterFeedback] {
        var result = feedback
        feedback = []
        let resources = drainReleasedFences()
        if !resources.isEmpty { result.append(.resourcesReleased(fences: resources)) }
        return result
    }

    public func drainReleasedFences() -> [ResourceFence] {
        released.drainAll { fences.refCount($0) == 0 }
    }

    public func drainReleasedFencesBatch(_ maxCount: Int) -> [ResourceFence] {
        released.drainBatch(maxCount) { fences.refCount($0) == 0 }
    }

    private func push(_ event: PresenterFeedback) { pushPresenterFeedback(event, into: &feedback) }
    private func recordReleasedFences(_ values: [ResourceFence]) {
        released.pushFiltering(values) { fences.refCount($0) == 0 }
    }

    private func recordSceneResult(_ result: PatchSceneResult, released: [ResourceFence]) {
        recordReleasedFences(released)
        stats.scrollClamps = presentAdding(stats.scrollClamps, result.scrollClamps)
        for rejection in result.fallbacks {
            stats.fallbackLayers = presentAdding(stats.fallbackLayers)
            push(.layerFallback(rejection))
        }
        for report in result.scrollReports { push(.scrollUpdated(report)) }
    }

    private func stepAndRun(_ event: PresentEvent) {
        for effect in stepPresent(&seq, state: &state, event: event) { run(effect) }
    }

    private func stepAndEmit(_ event: PresentEvent, emitNow: Bool) -> PresentedFrame? {
        var emitted: PresentedFrame?
        for effect in stepPresent(&seq, state: &state, event: event) {
            if case let .emitFrame(time) = effect, emitNow {
                let frame = sampleAndRecord(time)
                state.recordEmittedFrame(frame.frameId)
                emitted = frame
            } else {
                run(effect)
            }
        }
        if let emitted { settleIfStationary(emitted) }
        return emitted
    }

    private func settleIfStationary(_ frame: PresentedFrame) {
        if !frame.hasActiveMotion, let wake = state.nextWake {
            stepAndRun(.tick(attempt: wake.attempt, nowS: frame.timing.sampleTimeS, frameId: frame.frameId,
                             stillMoving: false, intervalS: config.safeIntervalS))
        }
    }

    private func sampleAndRecord(_ now: Double) -> PresentedFrame {
        let id = nextFrameId
        nextFrameId = nextFrameId.next()
        let time = monotonicTime(now)
        let target = nextTarget.flatMap { $0 >= time ? $0 : nil } ?? (time + config.safePresentLeadS)
        nextTarget = nil
        let start = measureCPU ? ProcessInfo.processInfo.systemUptime : nil
        let outcome = scene.sampleFrame(id, sampleTimeS: time, targetPresentS: target)
        let cpuMs = start.map { max(0, ProcessInfo.processInfo.systemUptime - $0) * 1_000 }
        let frame = outcome.frame
        stats.recordFrame(sampleTimeS: time, dirtyArea: frame.totalDamageArea, cpuMs: cpuMs)
        stats.scrollClamps = presentAdding(stats.scrollClamps, outcome.scrollClamps)
        for report in outcome.scrollReports { push(.scrollUpdated(report)) }
        for hint in frame.prefetchHints { push(.prefetchRequested(hint)) }
        fences.pinMany(frame.resourceFences)
        inFlight.append((id, frame.resourceFences))
        var retired: [ResourceFence] = []
        while inFlight.count > config.safeMaxInFlightGpuFrames {
            fences.unpinMany(inFlight.removeFirst().resources, released: &retired)
        }
        recordReleasedFences(retired)
        history.push(frame)
        deltas?.append(.push(frame))
        return frame
    }

    private func unpinAll(_ released: inout [ResourceFence]) {
        for frame in inFlight { fences.unpinMany(frame.resources, released: &released) }
        inFlight.removeAll(keepingCapacity: true)
    }

    private func run(_ effect: PresentEffect) {
        var retired: [ResourceFence] = []
        switch effect {
        case let .requestSnapshot(reason): push(.snapshotRequested(reason: reason))
        case let .notifySettled(id, time): push(.settled(frameId: id, atS: time))
        case let .invalidateSurface(generation):
            scene.setSurfaceGen(generation)
            history.invalidateSurface(generation)
            deltas?.append(.invalidateSurface(generation))
            unpinAll(&retired)
        case let .invalidateDevice(generation):
            scene.setDeviceGen(generation)
            history.invalidateDevice(generation)
            deltas?.append(.invalidateDevice(generation))
            unpinAll(&retired)
        case .releaseAllResources:
            history.clear()
            if deltas != nil { deltas = [.drainAll] }
            unpinAll(&retired)
            scene.clear(fences: &fences, released: &retired)
            fences.clear(released: &retired)
        case .commitSnapshot, .emitFrame, .scheduleTick, .cancelTick, .recordConfirmed, .recordDiscarded: break
        }
        recordReleasedFences(retired)
    }
}

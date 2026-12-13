import Foundation

/// The bridge issues synchronous scene commits and reads a coherent published
/// frame. The worker queues timestamp updates without blocking the render loop.
protocol PresenterBackend: AnyObject {
    var state: PresentState { get }
    var latestFrame: PresentedFrame? { get }
    var stats: PresentCadenceStats { get }
    var activeFenceCount: Int { get }
    var hasFenceBackpressure: Bool { get }
    var workerWakeups: UInt64 { get }
    func frameStatus(_ id: FrameId) -> FrameStatus?
    func frameTiming(_ id: FrameId) -> PresenterFrameTiming?
    func hitTest(_ query: HitQuery) -> HitOutcome
    func selectFrameForQuery(_ query: HitQuery) throws(HitRejectReason)
        -> (PresentedFrame, HitTimestampTrust, TargetRegistry)
    func drainFeedback() -> [PresenterFeedback]
    func drainReleasedFences() -> [ResourceFence]
    func drainReleasedFencesBatch(_ limit: Int) -> [ResourceFence]
    func shutdown()

    func submit(_ snapshot: SceneSnapshot, at time: Double) throws(PatchApplyError) -> PresentedFrame?
    func submit(_ patch: ScenePatch, at time: Double, expected: UInt64) throws(PatchApplyError) -> PresentedFrame?
    func updateTarget(_ id: FrameId, time: Double) -> Bool
    func settle(_ id: FrameId, actual: Double?) -> Bool
    func retire(_ id: FrameId)
    func invalidateSurface(_ generation: SurfaceGeneration)
    func invalidateDevice(_ generation: DeviceGeneration)
}

extension InlinePresenter: PresenterBackend {
    var workerWakeups: UInt64 { 0 }

    func submit(_ snapshot: SceneSnapshot, at time: Double) throws(PatchApplyError) -> PresentedFrame? {
        applySnapshot(snapshot, nowS: time)
    }

    func submit(_ patch: ScenePatch, at time: Double, expected: UInt64) throws(PatchApplyError) -> PresentedFrame? {
        try applyPatch(patch, nowS: time)
    }

    func updateTarget(_ id: FrameId, time: Double) -> Bool { setFrameTargetPresent(id, targetPresentS: time) }
    func settle(_ id: FrameId, actual: Double?) -> Bool {
        if let actual { return confirmPresented(id, actualPresentS: actual) }
        return markDiscarded(id)
    }
    func retire(_ id: FrameId) { retireGpuFrame(id) }
    func invalidateSurface(_ generation: SurfaceGeneration) { notifySurfaceChanged(generation) }
    func invalidateDevice(_ generation: DeviceGeneration) { notifyDeviceLost(generation) }
}

#if !os(WASI)
extension ThreadedPresenter: PresenterBackend {
    func submit(_ snapshot: SceneSnapshot, at time: Double) throws(PatchApplyError) -> PresentedFrame? {
        do { try submitSnapshot(snapshot, nowS: time) }
        catch { throw .stopped }
        guard sync() else { throw .stopped }
        return latestFrame
    }

    func submit(_ patch: ScenePatch, at time: Double, expected: UInt64) throws(PatchApplyError) -> PresentedFrame? {
        do { try submitPatch(patch, nowS: time) }
        catch {
            if error == .channelFullNeedsSnapshot {
                throw .needsSnapshot(.channelOverflow(expectedSeq: expected))
            }
            throw .stopped
        }
        guard sync() else { throw .stopped }
        return latestFrame
    }

    func updateTarget(_ id: FrameId, time: Double) -> Bool {
        (try? setFrameTargetPresent(id, targetPresentS: time)) != nil
    }

    func settle(_ id: FrameId, actual: Double?) -> Bool {
        do {
            if let actual { try confirmPresented(id, actualPresentS: actual) }
            else { try markDiscarded(id) }
            return sync()
        } catch {
            return false
        }
    }

    func retire(_ id: FrameId) { try? retireGpuFrame(id) }
    func invalidateSurface(_ generation: SurfaceGeneration) { try? notifySurfaceChanged(generation) }
    func invalidateDevice(_ generation: DeviceGeneration) { try? notifyDeviceLost(generation) }
}
#endif

/// The worker may signal the host exactly once between frame acquisitions.
final class PresenterHostWake: @unchecked Sendable {
    private let lock = NSLock()
    private var waker: Waker?
    private var pending = false

    func attach(_ waker: Waker) {
        lock.lock()
        if self.waker == nil {
            self.waker = waker
            pending = false
        }
        lock.unlock()
    }

    func signal() {
        lock.lock()
        let callback = pending ? nil : waker
        if callback != nil { pending = true }
        lock.unlock()
        callback?.wake()
    }

    func clear() {
        lock.lock()
        pending = false
        lock.unlock()
    }
}

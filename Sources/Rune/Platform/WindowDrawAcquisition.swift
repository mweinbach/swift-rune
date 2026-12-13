import Foundation

/// Simulate a post-step timeout to check that the next frame catches up
/// with *displayed* pixels. Count only frames patched by loopStep. A
/// reacquisition of one step must not consume another diagnostic tick.
final class WindowLoopMiss: @unchecked Sendable {
    static let configured = WindowLoopMiss(ProcessInfo.processInfo.environment["RUNE_MISS_LOOP_FRAMES"])

    private let every: UInt64
    private let lock = NSLock()
    private var seen: UInt64 = 0

    init(_ option: String?) {
        every = option.flatMap { UInt64($0) } ?? 0
    }

    func forced(_ frame: @autoclosure () -> RenderFrame) -> Bool {
        guard every > 0, frame().instanceStream?.patchBase != nil else { return false }
        return lock.withLock {
            defer { seen &+= 1 }
            return seen % every == every - 1
        }
    }
}

/// The view or its timer can be stepped before the display link yields a
/// drawable. Attribute the work on either side of that wait to the same
/// update and leave the time spent waiting out of the encode duration.
struct WindowDrawTiming: Sendable, Equatable {
    let started: Double
    let updateMs: Double

    init(postAcquire: Double, syncAt: Double, quietStep: Double? = nil) {
        let earlier = max(0, quietStep ?? 0)
        started = earlier <= postAcquire ? postAcquire - earlier : postAcquire
        updateMs = (earlier + max(0, syncAt - postAcquire)) * 1_000
    }
}

/// A quiet frame can latch a producer's new pixels *after* acquiring a
/// drawable. A new backdrop effect or blend space may need a different
/// layer configuration. Drop the old drawable before touching the layer,
/// then latch against the replacement without advancing the app again.
func acquireWindowDrawable<Drawable>(
    prepare: () -> Bool,
    acquire: () -> Drawable?,
    needsReconfiguration: () -> Bool,
    release: (Drawable) -> Void
) -> Result<Drawable, WindowMissed> {
    while prepare() {
        guard let drawable = acquire() else { return .failure(.timeout) }
        if !needsReconfiguration() { return .success(drawable) }
        release(drawable)
    }
    return .failure(.unconfigured)
}

#if os(macOS)
import AppKit
import Metal
import QuartzCore

extension MacOSDisplayLinkDriver {
    typealias AcquiredWindowDrawable = (drawable: CAMetalDrawable, lease: MetalDrawableLease)

    func acquirePreparedDrawable(
        from layer: CAMetalLayer, target: Double?, urgent: Bool,
        wideColor: Bool, blendReady: Bool, meter: SurfaceMeter?,
        depth: () -> WideColorDepth = { .float16 },
        usage: inout MetalDrawableUsage, loss: WindowGpuLoss,
        frame: () -> RenderFrame, demand: () -> DrawableReadDemand?,
        refresh: () -> Bool, discardLostRenderer: () -> Void
    ) -> (AcquiredWindowDrawable?, WindowMissed?, Double) {
        var ready = blendReady
        var postAcquire = CACurrentMediaTime()
        if WindowLoopMiss.configured.forced(frame()) {
            return (nil, .timeout, postAcquire)
        }
        let result = acquireWindowDrawable(prepare: {
            guard !loss.failed else { return false }
            let input = frame()
            if !ready {
                guard applyBlend(layer, srgbBlend: input.srgbBlend,
                                 wideColor: wideColor, meter: meter, depth: depth()) else { return false }
                ready = true
            }
            if usage.prepare(input, layer: layer, demand: demand()) {
                surfaceConfigured()
                meter?.configured()
            }
            return true
        }, acquire: {
            let next = FrameStageEmitter.withStage(.acquire) {
                acquireDrawable(from: layer, target: target, urgent: urgent)
            }
            if next != nil { loss.textureAcquired() }
            postAcquire = CACurrentMediaTime()
            return next
        }, needsReconfiguration: {
            let previous = frame().srgbBlend
            let previousDepth = depth()
            let refreshed = refresh()
            let changedDepth = wideColor && previousDepth != depth()
            guard refreshed || changedDepth else { return false }
            let input = frame()
            ready = !changedDepth && previous == input.srgbBlend
            return !ready || usage.needsReacquire(input, demand: demand())
        }, release: { dropped in
            dropped.lease.release()
            if loss.textureReleased() { discardLostRenderer() }
        })
        switch result {
        case .success(let drawable): return (drawable, nil, postAcquire)
        case .failure(let missed): return (nil, missed, postAcquire)
        }
    }

    /// Layer transfer changes invalidate both pacing records and the
    /// generation to which outstanding Metal completion tickets belong.
    @discardableResult
    func applyBlend(_ layer: CAMetalLayer, srgbBlend: Bool, wideColor: Bool, meter: SurfaceMeter?,
                    depth: WideColorDepth = .float16) -> Bool {
        let target = MetalWindowColor(layer, wide: wideColor, srgbBlend: srgbBlend, depth: depth)
        guard target.apply(to: layer) else { return target.matches(layer) }
        surfaceConfigured()
        meter?.configured()
        return true
    }
}
#endif

import Foundation
import RuneRef

private func canonicalBits(_ value: Float) -> UInt32 {
    value == 0 ? 0 : value.bitPattern
}

/// Surface identity outside of the draw list. A replacement of the same size
/// still needs its own first presentation.
struct PresentedSurface: Equatable, Sendable {
    enum AlphaMode: Equatable, Sendable { case opaque, premultiplied, straight }

    var swap: UInt64 = 0
    var hasAlpha = false
    var corners: Float = 0
    var format: UInt64 = 0
    var alphaMode = AlphaMode.opaque

    static func == (a: Self, b: Self) -> Bool {
        a.swap == b.swap && a.hasAlpha == b.hasAlpha && canonicalBits(a.corners) == canonicalBits(b.corners)
            && a.format == b.format && a.alphaMode == b.alphaMode
    }
}

private func sameElementShader(_ a: ElementShaderDraw, _ b: ElementShaderDraw) -> Bool {
    func equal(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Bool {
        canonicalBits(a.x) == canonicalBits(b.x) && canonicalBits(a.y) == canonicalBits(b.y)
            && canonicalBits(a.z) == canonicalBits(b.z) && canonicalBits(a.w) == canonicalBits(b.w)
    }
    return a.layerInstance == b.layerInstance && a.stateHash == b.stateHash
        && a.spec.contentHash == b.spec.contentHash && a.paramCount == b.paramCount
        && canonicalBits(a.logicalSize.x) == canonicalBits(b.logicalSize.x)
        && canonicalBits(a.logicalSize.y) == canonicalBits(b.logicalSize.y)
        && equal(a.elementRect, b.elementRect) && canonicalBits(a.scale) == canonicalBits(b.scale)
        && canonicalBits(a.time) == canonicalBits(b.time) && a.params.elementsEqual(b.params, by: equal)
}

/// A mailbox may publish between latching its planes and swapping the
/// drawable. Never let the resulting frame claim the newer revision.
struct PresentedSurfaceRevisions {
    private var revisions: [UInt64] = []

    mutating func capture(_ draws: [SurfaceDraw]) {
        revisions.removeAll(keepingCapacity: revisions.capacity / 4 <= max(8, draws.count))
        revisions.reserveCapacity(draws.count)
        for draw in draws { revisions.append(draw.surface.revision) }
    }

    func advanced(_ draws: [SurfaceDraw]) -> Bool {
        guard draws.count == revisions.count else { return true }
        return draws.indices.contains { draws[$0].surface.revision != revisions[$0] }
    }
}

/// Draw data owned by the last resting window frame. Swift arrays share storage
/// until changed. Native views and surfaces contribute immutable stamps, so
/// this cache never extends the lifetime of a drawable, video buffer or view.
struct SettledWindowFrame: Equatable {
    private let surface: PresentedSurface
    private let resumption: UploadResumption?
    private let generation: UInt64
    private let paint: UInt64

    /// Call only on the branch that skips presentation after an exact match.
    func restoreUnchangedUpload(since previous: Self?) {
        guard let previous, let resumption, previous.resumption === resumption else { return }
        resumption.record(skipped: generation, submitted: previous.generation, paint: previous.paint)
    }
    private let width: Int
    private let height: Int
    private let scale: Float
    private let windowScale: Float
    private let transparent: Bool
    private let srgbBlend: Bool
    private let clear: SIMD4<Float>
    private let fadeStops: SIMD2<UInt32>
    private let subpixel: RenderSubpixelGeometry
    private let glyphs: UInt64
    private let glyphPages: [UInt64]
    private let rawGlyphPages: [UInt64]
    private let glyphRasterized: UInt64
    private let glyphResets: UInt64
    private let images: UInt64
    private let imagePages: [UInt64]
    private let glyphFallback: [R8Atlas]
    private let imageFallback: [RGBA8Atlas]
    private let outlineStore: UUID?
    private let outlineGeneration: UInt64?
    private let subpixelOutlines: Bool?
    private let marks: [UInt32]
    private let instances: [RenderInstance]
    private let surfaces: [SurfaceStamp]
    private let materials: [MaterialDraw]
    private let nativeViews: [NativeViewStamp]
    private let hostDotCycles: [HostDotCycleDraw]
    private let shaders: [ElementShaderDraw]
    private let filters: FrameFilters

    init?(_ frame: RenderFrame, scale: Float, windowScale: Float? = nil, transparent: Bool = false,
          surface: PresentedSurface = .init(), composed: Bool = false, glyphResets: UInt64 = 0,
          nativeViews: [NativeViewDraw] = [], hostDotCycles: [HostDotCycleDraw] = []) {
        guard !composed, frame.elidedLayers.isEmpty, !frame.marks.contains(where: { $0 != 0 }),
              !frame.instances.contains(where: { $0.params.y == KIND_EFFECT }) else { return nil }
        self.surface = surface
        resumption = frame.instanceStream?.resumption
        generation = frame.instanceStream?.generation ?? 0
        paint = frame.instanceStream?.paint ?? 0
        width = frame.width
        height = frame.height
        self.scale = scale
        self.windowScale = windowScale ?? scale
        self.transparent = transparent
        srgbBlend = frame.srgbBlend
        clear = frame.clearColor
        fadeStops = SIMD2(canonicalBits(frame.fadeStops.x), canonicalBits(frame.fadeStops.y))
        subpixel = frame.subpixelGeometry
        glyphs = frame.glyphGeneration
        glyphPages = frame.glyphPageRevisions
        rawGlyphPages = frame.rawGlyphPageRevisions
        glyphRasterized = frame.glyphRasterized
        self.glyphResets = glyphResets
        images = frame.imageRevision
        imagePages = frame.imagePageRevisions
        // Publicly edited frames invalidate page receipts. In that case compare
        // the actual CPU pages so same-sized edits cannot silently reuse pixels.
        glyphFallback = glyphPages.isEmpty ? (frame.baseGlyphPages.isEmpty ? [frame.baseGlyphAtlas] : frame.baseGlyphPages) : []
        imageFallback = imagePages.isEmpty ? (frame.imagePages.isEmpty ? [frame.images] : frame.imagePages) : []
        outlineStore = frame.outlines?.storeID
        outlineGeneration = frame.outlines?.generation
        subpixelOutlines = frame.outlines?.requestsLCD
        marks = frame.marks
        instances = frame.instances
        surfaces = frame.surfaces.map { $0.stamp() }
        materials = frame.materials
        self.nativeViews = nativeViews.map { $0.stamp() }
        self.hostDotCycles = hostDotCycles
        shaders = frame.elementShaders
        filters = frame.filters
    }

    func matchesSurface(_ current: PresentedSurface) -> Bool { surface == current }

    static func == (a: Self, b: Self) -> Bool {
        guard a.surface == b.surface, a.width == b.width, a.height == b.height, a.scale == b.scale,
              a.windowScale == b.windowScale, a.transparent == b.transparent, a.subpixel == b.subpixel,
              a.srgbBlend == b.srgbBlend, a.clear == b.clear, a.fadeStops == b.fadeStops,
              a.glyphs == b.glyphs, a.glyphPages == b.glyphPages, a.rawGlyphPages == b.rawGlyphPages,
              a.glyphRasterized == b.glyphRasterized, a.glyphResets == b.glyphResets,
              a.images == b.images, a.imagePages == b.imagePages,
              a.glyphFallback == b.glyphFallback, a.imageFallback == b.imageFallback,
              a.outlineStore == b.outlineStore, a.outlineGeneration == b.outlineGeneration,
              a.subpixelOutlines == b.subpixelOutlines, a.marks == b.marks, a.filters == b.filters,
              a.surfaces == b.surfaces, a.materials == b.materials, a.nativeViews == b.nativeViews,
              a.hostDotCycles == b.hostDotCycles, a.shaders.elementsEqual(b.shaders, by: sameElementShader),
              a.instances.count == b.instances.count else { return false }
        // The instance contains packed bit fields carried in Float lanes, including NaN.
        return a.instances.withUnsafeBytes { x in
            b.instances.withUnsafeBytes { y in
                x.baseAddress == y.baseAddress || x.elementsEqual(y)
            }
        }
    }
}

/// Erased secondary windows share the same eligibility rules as a primary.
/// A still compositor can park until the next timer. Its pixels may depend
/// on data outside the UI display list, so there is no reusable pixel snapshot.
enum DesktopRestingFrame {
    case pixels(SettledWindowFrame)
    case composed

    var comparable: Bool {
        if case .pixels = self { return true }
        return false
    }

    func restoreUnchangedUpload(since previous: Self?) {
        guard case let .pixels(now) = self, case let .pixels(last) = previous else { return }
        now.restoreUnchangedUpload(since: last)
    }

    func unchanged(since previous: Self?) -> Bool {
        guard case let .pixels(now) = self, case let .pixels(last) = previous else { return false }
        return now == last
    }

    /// A compositor can invalidate the model or start motion while drawing.
    func submitted(_ source: (any SettledWindowSource)?, compositorAnimating: Bool) -> Self? {
        if case .composed = self, compositorAnimating || source?.canSettleComposite != true { return nil }
        return self
    }
}

protocol SettledWindowSource: AnyObject {
    func restingWindowFrame(_ frame: RenderFrame, surface: PresentedSurface) -> SettledWindowFrame?
    var quietAppEligible: Bool { get }
    var quietTickEligible: Bool { get }
    func pollProducer(at now: Double, wake: DesktopFrameWake, blocked: Bool) -> Bool
    var maxNativeMaterials: Int { get }
    func canReuseWindowFrame(_ frame: RenderFrame, wake: DesktopFrameWake) -> Bool
    var canSettleComposite: Bool { get }
    func pollRestingTimer(at now: Double, pollFallback: Bool,
                          compositorAnimating: () -> Bool, flushShell: () -> Bool) -> Bool
}

extension SettledWindowSource {
    func snapshotForRest(_ frame: RenderFrame, surface: PresentedSurface, composed: Bool) -> DesktopRestingFrame? {
        if composed { return canSettleComposite ? .composed : nil }
        return restingWindowFrame(frame, surface: surface).map(DesktopRestingFrame.pixels)
    }

    /// A host deadline might be for animation, cursor blink, an acquire
    /// retry or a timer. Only a resting timer can poll before acquiring.
    func pollWindowWake(at now: Double, wake: DesktopFrameWake, blocked: Bool, resting: Bool,
                        pollFallback: Bool = false, compositorAnimating: () -> Bool, flushShell: () -> Bool) -> Bool {
        guard wake == .timer else { return pollProducer(at: now, wake: wake, blocked: blocked) }
        guard resting && !blocked && !compositorAnimating() else { return true }
        return pollRestingTimer(at: now, pollFallback: pollFallback, compositorAnimating: compositorAnimating, flushShell: flushShell)
    }
}

extension Runtime: SettledWindowSource {
    /// Input, layout, live updates and a moved window all require another frame.
    var windowHasFrameWork: Bool {
        isStale || scrollMovedSinceLastFrame || hasPendingInput || livePending || hasPendingWindowFrame || windowEffects.hasWork
    }

    private var pendingPresentationWork: Bool {
        hasPendingInput || keysQueued || dragEndsPending || hasPendingActions || livePending ||
            textSystem.windowFontFamiliesBehind || hasPendingWindowFrame || windowEffects.hasWork ||
            hasPendingFrameCaptures || hasPendingSubtreeCaptures || hasCaptureAnswers || hasPendingAfterPresented ||
            hasAfterPresentedAnswers || hasPendingGpuResourceReads || companions.gpu.releaseDamage ||
            (companions.gpu.hosted && hasPendingShaderPrewarm) ||
            shaderClocksActive || animatedIconsShown || hasOtherPaintDeadline || animSources & AnimSource.video != 0 ||
            !imagePacker.dirtyImages.isNone || !allShownPixelsCurrent || retainedHostSubmission != nil ||
            hasBusyRetainedLayers || hasUncompositedRetainedFrame || presentBridge?.pendingPosePlan != nil ||
            wantsPendingPoseArm
    }

    /// A batch containing only unchanged conditional updates never asked
    /// for a poll. Arm its timers relative to delivery without advancing
    /// currentTime, so repeated deliveries cannot postpone a due timer.
    func keepResting(after requests: AppDrainedRequests<State>, at now: Double,
                     compositorAnimating: Bool = false) -> Bool {
        guard !requests.orderedUpdates.isEmpty, requests.onlyUpdates, requests.pollOnly,
              !requests.changedByUpdates, !compositorAnimating, !isAnimating,
              !windowHasFrameWork, !pendingPresentationWork, !hasDirtyVersionedShape() else { return false }
        schedulePendingWakes(from: now)
        return true
    }

    var canSettleComposite: Bool {
        liveVisible && !windowHasFrameWork && !isAnimating && !pendingPresentationWork
    }

    func pollRestingTimer(at now: Double, pollFallback: Bool,
                          compositorAnimating: () -> Bool, flushShell: () -> Bool) -> Bool {
        // A poll sharing the deadline of a held accessibility update cannot
        // consume the host turn before the native adapter has flushed it.
        if let due = accessibilityActivity.desktopDeadline, due <= now { return true }
        let clock = wallClock() ?? now
        let due = pollWakeDeadline().map { $0 <= clock } ?? (pollFallback && poll != nil)
        guard due, timerWake.restingWake() != true,
              canSettleComposite, !hasDirtyVersionedShape(),
              motionWakeDeadline().map({ $0 > clock }) ?? true,
              let stale = restingWake(at: now) else { return true }
        let shown = flushShell()
        let frame = shown && (stale || !canSettleComposite || hasDirtyVersionedShape() || compositorAnimating())
        restingWakeFrame(frame)
        return frame
    }

    private var restingAppEligible: Bool {
        liveVisible && !pendingPresentationWork && !pointerCaptured && activeDragOut == nil &&
            !hasDirtyVersionedShape() && !hasActiveRetainedLayers && presentBridge == nil &&
            nativeViews().isEmpty && hostDotCycles.isEmpty
    }

    /// An untouched pacing pulse may compare a previously displayed frame.
    /// Leave any pose-only submission with the retained renderer.
    var quietTickEligible: Bool {
        liveVisible && !windowHasFrameWork && !pendingPresentationWork &&
            !hasActiveRetainedLayers && !pointerCaptured && activeDragOut == nil
    }

    var quietAppEligible: Bool {
        !windowHasFrameWork && !isAnimating && restingAppEligible
    }

    /// The cheap app-only path cannot rely on renderer-specific side tables
    /// or advance a passive shape on a speculative timer tick.
    func restingAppRuntimeEligible(_ frame: RenderFrame) -> Bool {
        restingAppEligible && frame.surfaces.isEmpty && frame.materials.isEmpty &&
            frame.elementShaders.isEmpty && frame.filters.isEmpty && frame.elidedLayers.isEmpty &&
            !frame.marks.contains { $0 != 0 } && !frame.instances.contains { $0.params.y == KIND_EFFECT }
    }

    /// The full comparison additionally handles static materials, surface
    /// placements, native view geometry, shader uniforms and filter passes.
    func restingWindowFrame(_ frame: RenderFrame, surface: PresentedSurface = .init()) -> SettledWindowFrame? {
        guard liveVisible, !isAnimating, !pendingPresentationWork,
              frame.imageRevision == imagePacker.revision,
              frame.glyphGeneration == textSystem.glyphAtlas.generation else { return nil }
        return SettledWindowFrame(frame, scale: pixelScale, windowScale: windowScale(),
                                  transparent: windowEffects.transparent, surface: surface,
                                  glyphResets: textSystem.glyphAtlas.resets, nativeViews: nativeViews(),
                                  hostDotCycles: hostDotCycles)
    }
}

enum DesktopFrameWake {
    case redraw, timer, app, displayTick
}

extension Runtime {
    /// A timer may compare the complete presentation. A plain app wake is
    /// admitted only when no native side effect can require another draw.
    func canReuseWindowFrame(_ frame: RenderFrame, wake: DesktopFrameWake) -> Bool {
        switch wake {
        case .timer: return true
        case .displayTick: return quietTickEligible
        case .app: return !isStale && restingAppRuntimeEligible(frame)
        case .redraw: return false
        }
    }

    /// Linux and Windows do not have an active display link. A future
    /// timer stays scheduled, even when it falls inside the next refresh
    /// interval. Only a paced AppKit display link treats it as a frame ask.
    func desktopRestingFrame(_ frame: RenderFrame, surface: PresentedSurface,
                             composed: Bool) -> DesktopRestingFrame? {
        guard !windowHasFrameWork else { return nil }
        return snapshotForRest(frame, surface: surface, composed: composed)
    }

    func desktopRestingFrame(_ frame: RenderFrame, surface: PresentedSurface) -> SettledWindowFrame? {
        guard !windowHasFrameWork else { return nil }
        return restingWindowFrame(frame, surface: surface)
    }
}

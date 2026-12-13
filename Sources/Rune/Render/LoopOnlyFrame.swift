import Foundation
import RuneMotion
import RuneRef

/// Describes why a frame could not run as a loop-only fast path (`window/loop_frame.rs`, `#1136`).
public enum LoopOnlyFallbackReason: String, Sendable, Equatable {
    case noEligibleLoops = "no-eligible-loops"
    case pendingCommit = "pending-commit"
    case otherMotionActive = "other-motion-active"
    case unsupportedLoopKind = "unsupported-loop-kind"
    case surfaceReconfigured = "surface-reconfigured"
    case reducedMotion = "reduced-motion"
    case noRetainedFrame = "no-retained-frame"
}

/// Recorded opacity-cycle dot instance eligible for loop-only patching (`runtime/paint/cycle.rs`, `#1136`).
public struct LoopOnlyCycleSlot: Sendable, Equatable {
    public var instanceIndex: Int
    public var nodeId: NodeId
    public var baseColor: Color
    public var inheritedAlpha: Float
    public var cycle: Cycle
    public var phaseOffset: Float
    public var rectPx: SIMD4<Float>
    public var srgbBlend: Bool

    public init(
        instanceIndex: Int,
        nodeId: NodeId,
        baseColor: Color,
        inheritedAlpha: Float,
        cycle: Cycle,
        phaseOffset: Float = 0,
        rectPx: SIMD4<Float>,
        srgbBlend: Bool
    ) {
        self.instanceIndex = instanceIndex
        self.nodeId = nodeId
        self.baseColor = baseColor
        self.inheritedAlpha = inheritedAlpha
        self.cycle = cycle
        self.phaseOffset = phaseOffset
        self.rectPx = rectPx
        self.srgbBlend = srgbBlend
    }

    /// Evaluates the patched fill color at `elapsed` seconds.
    public func fill(at elapsed: Double) -> SIMD4<Float> {
        let opacity = max(0, min(1, cycle.sample(at: elapsed + Double(phaseOffset)) * inheritedAlpha))
        let c = Color(r: baseColor.r, g: baseColor.g, b: baseColor.b, a: baseColor.a * opacity)
        return srgbBlend ? c.premulSRGB() : c.premul()
    }
}

/// Recorded horizontal opposing slide-shimmer window eligible for loop-only patching
/// (`runtime/paint/slide.rs`, `#1136`).
///
/// Paint and the loop-only step pose the sliding clip window from the same `anchorRectPx`, so
/// both paths produce identical clip edges and soft-fade parameters.
public struct LoopOnlySlideSlot: Sendable, Equatable {
    public var instanceIndices: Range<Int>
    public var nodeId: NodeId
    /// Anchor rectangle `[x0, y0, x1, y1]` in device pixels from which horizontal slide offset is measured.
    public var anchorRectPx: SIMD4<Float>
    /// Slide travel range `(fromPx, toPx)` along the horizontal axis.
    public var fromPx: Float
    public var toPx: Float
    public var duration: Double
    public var phaseOffset: Double
    public var softFadeLeftPx: Float
    public var softFadeRightPx: Float
    /// Outer ancestor clip `[x0, y0, x1, y1]` in device pixels.
    public var outerClipPx: SIMD4<Float>

    public init(
        instanceIndices: Range<Int>,
        nodeId: NodeId,
        anchorRectPx: SIMD4<Float>,
        fromPx: Float,
        toPx: Float,
        duration: Double,
        phaseOffset: Double = 0,
        softFadeLeftPx: Float = 0,
        softFadeRightPx: Float = 0,
        outerClipPx: SIMD4<Float> = NO_CLIP
    ) {
        self.instanceIndices = instanceIndices
        self.nodeId = nodeId
        self.anchorRectPx = anchorRectPx
        self.fromPx = fromPx
        self.toPx = toPx
        self.duration = duration
        self.phaseOffset = phaseOffset
        self.softFadeLeftPx = softFadeLeftPx
        self.softFadeRightPx = softFadeRightPx
        self.outerClipPx = outerClipPx
    }

    /// Computes the horizontal slide offset in device pixels at `elapsed` seconds.
    public func slideOffsetPx(at elapsed: Double) -> Float {
        guard duration > 0 else { return fromPx }
        let raw = (elapsed + phaseOffset).truncatingRemainder(dividingBy: duration)
        let wrapped = raw < 0 ? raw + duration : raw
        let u = Float(wrapped / duration)
        return fromPx + (toPx - fromPx) * u
    }

    /// Computes the posed horizontal clip `[x0, y0, x1, y1]` in device pixels (top/bottom snapped,
    /// horizontal edges gliding from `anchorRectPx`).
    public func clipRectPx(at elapsed: Double, snapHorizontal: Bool = false) -> SIMD4<Float> {
        let dx = slideOffsetPx(at: elapsed)
        let rawX0 = anchorRectPx.x + dx
        let rawX1 = anchorRectPx.z + dx
        let x0 = snapHorizontal ? rawX0.rounded() : rawX0
        let x1 = snapHorizontal ? rawX1.rounded() : rawX1
        let y0 = anchorRectPx.y.rounded()
        let y1 = anchorRectPx.w.rounded()
        return SIMD4<Float>(
            max(x0, outerClipPx.x),
            max(y0, outerClipPx.y),
            min(x1, outerClipPx.z),
            min(y1, outerClipPx.w)
        )
    }
}

/// Patched loop-only frame delta produced without running `poll`, view, layout, or full paint (`#1136`).
public struct LoopOnlyStepResult: Sendable, Equatable {
    public var patchedIndices: [Int]
    public var dirtyRectsPx: [SIMD4<Float>]
    public var changed: Bool

    public init(patchedIndices: [Int], dirtyRectsPx: [SIMD4<Float>], changed: Bool) {
        self.patchedIndices = patchedIndices
        self.dirtyRectsPx = dirtyRectsPx
        self.changed = changed
    }
}

/// Plan of eligible loop-only slots captured from the most recent ordinary frame (`#1136`).
public struct LoopOnlyPlan: Sendable, Equatable {
    public var cycleSlots: [LoopOnlyCycleSlot] = []
    public var slideSlots: [LoopOnlySlideSlot] = []
    public var ineligibleReason: LoopOnlyFallbackReason?

    public init(
        cycleSlots: [LoopOnlyCycleSlot] = [],
        slideSlots: [LoopOnlySlideSlot] = [],
        ineligibleReason: LoopOnlyFallbackReason? = nil
    ) {
        self.cycleSlots = cycleSlots
        self.slideSlots = slideSlots
        self.ineligibleReason = ineligibleReason
    }

    public var isEligible: Bool {
        ineligibleReason == nil && (!cycleSlots.isEmpty || !slideSlots.isEmpty)
    }

    /// Patches `instances` in place for `elapsed` seconds, returning changed instance indices and dirty pixel rects.
    public func apply(to instances: inout [RenderInstance], at elapsed: Double, snapSlideHorizontal: Bool = false) -> LoopOnlyStepResult {
        guard isEligible else {
            return LoopOnlyStepResult(patchedIndices: [], dirtyRectsPx: [], changed: false)
        }
        var patched: [Int] = []
        var dirty: [SIMD4<Float>] = []

        for slot in cycleSlots {
            guard instances.indices.contains(slot.instanceIndex) else { continue }
            let nextFill = slot.fill(at: elapsed)
            if instances[slot.instanceIndex].fill != nextFill {
                instances[slot.instanceIndex].fill = nextFill
                patched.append(slot.instanceIndex)
                dirty.append(slot.rectPx)
            }
        }

        for slot in slideSlots {
            let nextClip = slot.clipRectPx(at: elapsed, snapHorizontal: snapSlideHorizontal)
            var slotChanged = false
            for idx in slot.instanceIndices where instances.indices.contains(idx) {
                let prevClip = instances[idx].clip
                if prevClip != nextClip {
                    instances[idx].clip = nextClip
                    patched.append(idx)
                    if !slotChanged {
                        dirty.append(SIMD4<Float>(
                            min(prevClip.x, nextClip.x),
                            min(prevClip.y, nextClip.y),
                            max(prevClip.z, nextClip.z),
                            max(prevClip.w, nextClip.w)
                        ))
                        slotChanged = true
                    }
                }
            }
        }

        return LoopOnlyStepResult(patchedIndices: patched, dirtyRectsPx: dirty, changed: !patched.isEmpty)
    }
}

/// Differential harness for `RUNE_LOOP_CHECK=1` (instance comparison) and `RUNE_LOOP_CHECK=2` (pixel check),
/// matching `crates/rune/src/tooling/loop_check.rs` (`#1136`).
public struct LoopOnlyCheck: Sendable, Equatable {
    public enum Mode: Int, Sendable, Equatable {
        case off = 0
        case instances = 1
        case pixels = 2
    }

    public var mode: Mode
    public var compared: Int = 0
    public var differed: Int = 0
    public var skippedByReason: [LoopOnlyFallbackReason: Int] = [:]

    public init(mode: Mode) {
        self.mode = mode
    }

    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> LoopOnlyCheck {
        let raw = env["RUNE_LOOP_CHECK"].flatMap(Int.init) ?? 0
        return LoopOnlyCheck(mode: Mode(rawValue: raw) ?? .off)
    }

    public mutating func recordSkipped(_ reason: LoopOnlyFallbackReason) {
        skippedByReason[reason, default: 0] += 1
    }

    /// Compares a loop-only patched instance array against the full ordinary frame's instances.
    /// Returns `true` when bit-identical.
    @discardableResult
    public mutating func compareInstances(stepped: [RenderInstance], ordinary: [RenderInstance]) -> Bool {
        compared += 1
        let same = stepped.count == ordinary.count && zip(stepped, ordinary).allSatisfy { a, b in
            a.rect == b.rect && a.radii == b.radii && a.fill == b.fill && a.border == b.border
                && a.params == b.params && a.uv == b.uv && a.clip == b.clip && a.fade == b.fade
        }
        if !same { differed += 1 }
        return same
    }

    /// Exit code 3 when `RUNE_LOOP_CHECK` is active and either no step was compared or any differed (`#1136`).
    public var failedExitCode: Int32? {
        guard mode != .off else { return nil }
        return (compared == 0 || differed > 0) ? 3 : nil
    }
}

// MARK: - Window & Overlay Loop-Only Gates (`window/surface/loop_frame.rs`, `overlay/frame.rs`, `#3040`, `#3081`)

/// Tracks whether anything other than loops touched a window since the last frame
/// (`crates/rune/src/window/surface/loop_frame.rs::LoopFrame`, `#3040`).
public struct LoopFrame: Sendable, Equatable {
    private var touch: TouchKind = .untouched

    public init() {}

    /// Marks the window as touched by input, resize, theme, fullscreen, or app wake so the next
    /// frame runs an ordinary full frame instead of a loop-only step.
    public mutating func touched() {
        touch = .other
    }

    public mutating func touchedWheel() {
        if touch == .untouched { touch = .wheelOnly }
    }

    public var isUntouched: Bool { touch == .untouched }

    public mutating func takeTouch() -> TouchKind {
        defer { touch = .untouched }
        return touch
    }

    /// Returns `true` when nothing touched the window since the previous call, resetting the flag
    /// for the following frame.
    public mutating func onlyLoops() -> Bool {
        takeTouch() == .untouched
    }
}

public enum TouchKind: Sendable, Equatable {
    case untouched, wheelOnly, other
}

public enum FrameDecision: Sendable, Equatable {
    case full, loopOnly, poseOnly
}

public struct PoseGate: Sendable, Equatable {
    public var touch: TouchKind
    public var hasActiveRetained: Bool
    public var hasBusyRetained: Bool
    public var runtimeAllowsPose: Bool
    public var compositorDrawsOwn: Bool
    public var srgbMatches: Bool

    public init(touch: TouchKind = .untouched, hasActiveRetained: Bool = false, hasBusyRetained: Bool = false,
                runtimeAllowsPose: Bool = false, compositorDrawsOwn: Bool = false, srgbMatches: Bool = false) {
        self.touch = touch
        self.hasActiveRetained = hasActiveRetained
        self.hasBusyRetained = hasBusyRetained
        self.runtimeAllowsPose = runtimeAllowsPose
        self.compositorDrawsOwn = compositorDrawsOwn
        self.srgbMatches = srgbMatches
    }
}

/// A wheel may reuse an armed layer while input unrelated to scrolling
/// must first be applied to a full frame.
public func decideFramePath(_ loopGate: LoopGate, _ poseGate: PoseGate) -> FrameDecision {
    if poseGate.hasActiveRetained, poseGate.runtimeAllowsPose, poseGate.touch != .other,
       !poseGate.compositorDrawsOwn, poseGate.srgbMatches {
        var clean = loopGate
        clean.untouched = true
        if clean.allowed { return .poseOnly }
    }
    return loopGate.allowed && !poseGate.hasBusyRetained ? .loopOnly : .full
}

/// Host conditions that allow a window frame woken only by loops to run `loop_step` and `armLoop`
/// instead of an ordinary full frame (`crates/rune/src/window/surface/loop_frame.rs::LoopGate`, `#3040`).
public struct LoopGate: Sendable, Equatable {
    public var untouched: Bool
    public var appWakePending: Bool
    public var hidden: Bool
    public var liveResize: Bool
    public var tracing: Bool
    public var windowFramePending: Bool
    public var frameMoving: Bool
    public var compositorAnimating: Bool
    public var nativeBlocking: Bool

    public init(
        untouched: Bool = false,
        appWakePending: Bool = false,
        hidden: Bool = false,
        liveResize: Bool = false,
        tracing: Bool = false,
        windowFramePending: Bool = false,
        frameMoving: Bool = false,
        compositorAnimating: Bool = false,
        nativeBlocking: Bool = false
    ) {
        self.untouched = untouched
        self.appWakePending = appWakePending
        self.hidden = hidden
        self.liveResize = liveResize
        self.tracing = tracing
        self.windowFramePending = windowFramePending
        self.frameMoving = frameMoving
        self.compositorAnimating = compositorAnimating
        self.nativeBlocking = nativeBlocking
    }

    /// Whether this window frame may take the loop-only fast path.
    public var allowed: Bool {
        untouched
            && !appWakePending
            && !hidden
            && !liveResize
            && !tracing
            && !windowFramePending
            && !frameMoving
            && !compositorAnimating
            && !nativeBlocking
    }
}

/// Host conditions that allow an overlay frame woken only by its own loops to take `loop_step`
/// and `armLoop` instead of an ordinary full frame (`crates/rune/src/overlay/frame.rs::LoopGate`, `#3081`).
public struct OverlayLoopGate: Sendable, Equatable {
    public var dirty: Bool
    public var inputWaiting: Bool
    public var hidden: Bool
    public var prewarm: Bool
    public var firstSurfaceFrame: Bool
    public var awaitingFrame: Bool
    public var hasCompositor: Bool
    public var appWakePending: Bool
    public var nativeBlocking: Bool

    public init(
        dirty: Bool = false,
        inputWaiting: Bool = false,
        hidden: Bool = false,
        prewarm: Bool = false,
        firstSurfaceFrame: Bool = false,
        awaitingFrame: Bool = false,
        hasCompositor: Bool = false,
        appWakePending: Bool = false,
        nativeBlocking: Bool = false
    ) {
        self.dirty = dirty
        self.inputWaiting = inputWaiting
        self.hidden = hidden
        self.prewarm = prewarm
        self.firstSurfaceFrame = firstSurfaceFrame
        self.awaitingFrame = awaitingFrame
        self.hasCompositor = hasCompositor
        self.appWakePending = appWakePending
        self.nativeBlocking = nativeBlocking
    }

    /// Whether this overlay frame may take the loop-only fast path.
    public var allowed: Bool {
        !dirty
            && !inputWaiting
            && !hidden
            && !prewarm
            && !firstSurfaceFrame
            && !awaitingFrame
            && !hasCompositor
            && !appWakePending
            && !nativeBlocking
    }
}

// MARK: - Surface Damage Planner with Full Layer-Scope Expansion (`window/surface/damage.rs`, `#3040`, `#3079`, `#3081`)

/// Glyph atlas snapshot `FrameDamage` inspects to determine whether unchanged glyph instances
/// may sample different texels than in the previous frame (`window/surface/damage.rs::GlyphAtlas`).
public struct FrameDamageGlyphAtlas: Sendable, Equatable {
    public var resets: UInt64
    public var rasterized: UInt64
    public var dirtyRows: Bool
    public var pendingFills: Bool

    public init(
        resets: UInt64 = 0,
        rasterized: UInt64 = 0,
        dirtyRows: Bool = false,
        pendingFills: Bool = false
    ) {
        self.resets = resets
        self.rasterized = rasterized
        self.dirtyRows = dirtyRows
        self.pendingFills = pendingFills
    }
}

/// Changed rectangles `[x0, y0, x1, y1]` in device pixels (`window/surface/damage.rs::Area`).
public enum FrameDamageArea: Sendable, Equatable {
    case all
    case many
    case rects([SIMD4<UInt32>])
}

/// Partial or whole frame draw plan (`window/surface/damage.rs::Plan`).
public enum FrameDamagePlan: Sendable, Equatable {
    /// Draw the entire target, with reason string.
    case all(String)
    /// Redraw `draw` (`[x, y, width, height]` each) and present `present` (`[x0, y0, x1, y1]` each).
    case part(draw: [SIMD4<UInt32>], present: [SIMD4<Int32>])
    /// Only the residual rectangles are drawn. Presentation must also
    /// include the shifted destination, which is copied from a prior frame.
    case scrollBlit(blit: ScrollBlit, draw: [SIMD4<UInt32>], present: [SIMD4<Int32>])
}

/// Reusable scratch allocations for `FrameDamage.changed` (`window/surface/damage.rs::Scratch`, `#3079`).
public struct FrameDamageScratch: Sendable {
    var oldHashes: [UInt64] = []
    var newHashes: [UInt64] = []
    var counts: [UInt64: (Int32, Int)] = [:]
    var each: [SIMD4<UInt32>] = []
    var oldLayers: [UInt64] = []
    var newLayers: [UInt64] = []
    var clipStack: [SIMD4<UInt32>] = []
    var diffs: [Int] = []
    var fastOld: [(UInt64, Int)] = []
    var fastNew: [(UInt64, Int)] = []
    var symPairs: [FrameDamage.SymmetricPair] = []
    var symHoles: [SIMD4<UInt32>] = []
    var suffixOccluders: [SIMD4<UInt32>] = []
    var subtraction: [SIMD4<UInt32>] = []
    var smallFrames = 0
    var smallPeak = 0

    public init() {}
}

/// Tracks instance-list damage across frames, including loop-only patching (`canPatchLoop`, `patched`)
/// and full layer-scope expansion for changed `KIND_LAYER` markers (`#3079`, `#3040`, `#3081`).
public struct FrameDamage: Sendable {
    public static let maxRects: Int = 8
    public static let mostShare: Float = 0.6
    public static let manyLimit: Int = 1024
    public static let wholeFrames = ProcessInfo.processInfo.environment["RUNE_WHOLE_FRAMES"] == "1"

    private struct Shape: Equatable, Sendable {
        var width: UInt32
        var height: UInt32
        var clear: SIMD4<Float>
        var swap: UInt64
        var atlasResets: UInt64
        var fadeStops: SIMD2<UInt32>
    }

    private var last: [RenderInstance] = []
    private var shape: Shape?
    private var atlasRasterized: UInt64 = 0
    private var scratch = FrameDamageScratch()
    private var scrolling = ScrollDamage.Scratch()
    public private(set) var seen: SIMD4<UInt32>?
    /// An otherwise unchanged image still submits one physical pixel to
    /// preserve the presentation cadence. It adds no visual damage.
    public private(set) var syntheticPresent = false

    private static func fadeBits(_ value: SIMD2<Float>) -> SIMD2<UInt32> {
        SIMD2(value.x == 0 ? 0 : value.x.bitPattern, value.y == 0 ? 0 : value.y.bitPattern)
    }

    public init() {}

    var storageBytes: Int { DamageMemory.bytes(last) + scratch.storageBytes + scrolling.storageBytes }

    mutating func trimUnused() {
        scratch.trimUnused()
        scrolling = ScrollDamage.Scratch()
    }

    /// Marks the swapchain/surface as reset so the next frame draws whole (`Damage::reset`).
    public mutating func reset() {
        syntheticPresent = false
        seen = nil
        shape = nil
    }

    /// Hardware uploaders own the last submitted instance array. Retaining
    /// another reference here would defeat their idle demotion to hashes.
    mutating func releaseInstanceCopy() { last = [] }

    /// True when the last frame drew into `swap` at `size` and `clear` (`Damage::current`).
    public func current(size: (UInt32, UInt32), clear: SIMD4<Float>, swap: UInt64) -> Bool {
        guard let shape else { return false }
        return shape.width == size.0 && shape.height == size.1 && shape.clear == clear && shape.swap == swap
    }

    /// Checks whether a loop-only frame may patch only `patched` instead of planning a full diff
    /// (`Damage::can_patch_loop`, `#3040`, `#3081`).
    public func canPatchLoop(
        instances: [RenderInstance],
        patched: [UInt32],
        size: (UInt32, UInt32),
        clear: SIMD4<Float>,
        swap: UInt64,
        atlas: FrameDamageGlyphAtlas,
        fadeStops: SIMD2<Float> = .zero,
        forceWholeFrames: Bool? = nil
    ) -> Result<Void, LoopDamageDecline> {
        canPatchLoop(previous: last, instances: instances, patched: patched, size: size, clear: clear, swap: swap,
                     atlas: atlas, fadeStops: fadeStops, forceWholeFrames: forceWholeFrames)
    }

    public func canPatchLoop(
        previous: [RenderInstance]?, instances: [RenderInstance], patched: [UInt32],
        size: (UInt32, UInt32), clear: SIMD4<Float>, swap: UInt64, atlas: FrameDamageGlyphAtlas,
        fadeStops: SIMD2<Float> = .zero, forceWholeFrames: Bool? = nil
    ) -> Result<Void, LoopDamageDecline> {
        if forceWholeFrames ?? Self.wholeFrames {
            return .failure(LoopDamageDecline("whole frames"))
        }
        if !current(size: size, clear: clear, swap: swap) {
            return .failure(LoopDamageDecline("a new swap chain"))
        }
        guard shape?.fadeStops == Self.fadeBits(fadeStops) else {
            return .failure(LoopDamageDecline("fade stops"))
        }
        guard previous != nil else { return .failure(LoopDamageDecline("no previous frame")) }
        guard let shape, !atlas.dirtyRows,
              shape.atlasResets == atlas.resets,
              atlasRasterized == atlas.rasterized,
              !atlas.pendingFills else {
            return .failure(LoopDamageDecline("glyph atlas"))
        }
        return .success(())
    }

    /// Records the patched indices of a loop-only frame (`Damage::patched`, `#3040`, `#3081`).
    public mutating func patched(instances: [RenderInstance], indices: [UInt32]) {
        guard last.count == instances.count else {
            shape = nil
            return
        }
        for rawIdx in indices {
            let idx = Int(rawIdx)
            if idx < instances.count {
                last[idx] = instances[idx]
            }
        }
    }

    /// Plans partial or whole redraw for `instances` into `size` cleared to `clear` (`Damage::plan`, `#3079`).
    public mutating func plan(
        instances: [RenderInstance],
        size: (UInt32, UInt32),
        clear: SIMD4<Float>,
        swap: UInt64,
        atlas: FrameDamageGlyphAtlas = FrameDamageGlyphAtlas(),
        fadeStops: SIMD2<Float> = .zero,
        inPlace: Bool = true,
        forceWholeFrames: Bool? = nil,
        allowScroll: Bool = false
    ) -> FrameDamagePlan {
        planWithImages(previous: last, instances: instances, size: size, clear: clear, swap: swap, atlas: atlas,
                       fadeStops: fadeStops, inPlace: inPlace, forceWholeFrames: forceWholeFrames,
                       allowScroll: allowScroll).plan
    }

    public mutating func planWithImages(
        instances: [RenderInstance], size: (UInt32, UInt32), clear: SIMD4<Float>, swap: UInt64,
        atlas: FrameDamageGlyphAtlas = FrameDamageGlyphAtlas(), fadeStops: SIMD2<Float> = .zero,
        inPlace: Bool = true, forceWholeFrames: Bool? = nil, dirtyImages: [DirtyAtlasRect],
        dirtySurfaces: [SIMD4<UInt32>] = [], skipPrefix: Int = 0, allowScroll: Bool = false
    ) -> FrameImageDamagePlan {
        planWithImages(previous: last, instances: instances, size: size, clear: clear, swap: swap, atlas: atlas,
                       fadeStops: fadeStops, inPlace: inPlace, forceWholeFrames: forceWholeFrames,
                       dirtyImages: dirtyImages, dirtySurfaces: dirtySurfaces,
                       skipPrefix: skipPrefix, allowScroll: allowScroll)
    }

    /// Merge localized native surface damage (integer screen edges, not xywh)
    /// with image damage. A moved or removed surface supplies both old and new bounds.
    public mutating func planWithImagesAndSurfacesInline(
        previous: [RenderInstance]?, instances: [RenderInstance], size: (UInt32, UInt32),
        clear: SIMD4<Float>, swap: UInt64, atlas: FrameDamageGlyphAtlas = FrameDamageGlyphAtlas(),
        fadeStops: SIMD2<Float> = .zero, inPlace: Bool = true, forceWholeFrames: Bool? = nil,
        dirtyImages: [DirtyAtlasRect] = [], dirtySurfaces: [SIMD4<UInt32>],
        skipPrefix: Int = 0, allowScroll: Bool = false
    ) -> FrameImageDamagePlan {
        planWithImages(previous: previous, instances: instances, size: size, clear: clear, swap: swap,
                       atlas: atlas, fadeStops: fadeStops, inPlace: inPlace, forceWholeFrames: forceWholeFrames,
                       dirtyImages: dirtyImages, dirtySurfaces: dirtySurfaces,
                       skipPrefix: skipPrefix, allowScroll: allowScroll)
    }

    /// A renderer that already owns a packed stream can lend its previous
    /// bytes. Missing history always forces a full redraw.
    public mutating func planWithImages(
        previous: [RenderInstance]?, instances: [RenderInstance], size: (UInt32, UInt32),
        clear: SIMD4<Float>, swap: UInt64, atlas: FrameDamageGlyphAtlas = FrameDamageGlyphAtlas(),
        fadeStops: SIMD2<Float> = .zero, inPlace: Bool = true, forceWholeFrames: Bool? = nil,
        dirtyImages: [DirtyAtlasRect] = [], dirtySurfaces: [SIMD4<UInt32>] = [],
        skipPrefix: Int = 0, allowScroll: Bool = false
    ) -> FrameImageDamagePlan {
        syntheticPresent = false
        seen = nil
        guard size.0 > 0, size.1 > 0 else {
            reset()
            return FrameImageDamagePlan(plan: .all("empty"))
        }
        let next = Shape(width: size.0, height: size.1, clear: clear, swap: swap, atlasResets: atlas.resets,
                         fadeStops: Self.fadeBits(fadeStops))
        var scrolled = false
        defer {
            if !scrolled { scrolling.noteUnused() }
            last = instances
            shape = next
            atlasRasterized = atlas.rasterized
        }
        if forceWholeFrames ?? Self.wholeFrames { return FrameImageDamagePlan(plan: .all("whole frames")) }
        if !inPlace { return FrameImageDamagePlan(plan: .all("not in place")) }
        guard supportsDamageClear(clear) else { return FrameImageDamagePlan(plan: .all("translucent clear")) }
        guard current(size: size, clear: clear, swap: swap) else {
            return FrameImageDamagePlan(plan: .all("new size, colour or swap chain"))
        }
        guard shape?.fadeStops == next.fadeStops else { return FrameImageDamagePlan(plan: .all("fade stops")) }
        guard shape?.atlasResets == atlas.resets else { return FrameImageDamagePlan(plan: .all("glyph atlas reset")) }
        let rasterChanged = atlas.rasterized != atlasRasterized
        if atlas.pendingFills && !rasterChanged { return FrameImageDamagePlan(plan: .all("glyph atlas fill")) }
        guard let previous else { return FrameImageDamagePlan(plan: .all("no previous frame")) }

        let overwrite = atlas.dirtyRows && !rasterChanged
        let (changed, rawUnchanged) = Self.changedWithOcclusion(
            old: previous, new: instances, size: size, scratch: &scratch,
            allowOcclusion: !overwrite, skipPrefix: skipPrefix
        )
        var fullReason: String?
        var rects: [PixelRect] = []
        switch changed {
        case .many: fullReason = "many changed"
        case .all: fullReason = "reordered"
        case .rects(let changedRects):
            rects = changedRects
            seen = rects.reduce(nil) { union, r in union.map { Self.joinRect($0, r) } ?? r }
            if (rects.isEmpty && rawUnchanged && (atlas.dirtyRows || atlas.pendingFills || rasterChanged))
                || (overwrite && !Self.allGlyphsCovered(instances, by: rects, size: size)) {
                return FrameImageDamagePlan(plan: .all("glyph atlas"))
            }
            if Self.tooLarge(rects, size: size) { fullReason = "most of it changed" }
        }
        #if os(WASI)
        let canScroll = false
        #else
        let canScroll = allowScroll && !overwrite && dirtySurfaces.isEmpty
        #endif

        // A large movement can still be cheap to scroll when uploads only
        // touch a few thumbnails. Project their atlas writes once and retain
        // the earliest affected instance for cached backdrop invalidation.
        var firstDirtyImage: Int?
        var extra: [PixelRect] = []
        var firstForScroll: Int?
        if !dirtyImages.isEmpty && (fullReason == nil || canScroll) {
            switch Self.collectImageDamage(instances, dirty: dirtyImages, size: size, clipStack: &scratch.clipStack) {
            case .none: break
            case .whole:
                if let fullReason { return FrameImageDamagePlan(plan: .all(fullReason)) }
                seen = nil
                return FrameImageDamagePlan(plan: .all("image"))
            case let .rects(uploads, first):
                extra = uploads
                firstForScroll = first
                if fullReason == nil {
                    firstDirtyImage = first
                    if !uploads.isEmpty {
                        for r in uploads { seen = seen.map { Self.joinRect($0, r) } ?? r }
                        rects = Self.finishRects(rects + uploads, size: size)
                        if Self.tooLarge(rects, size: size) { fullReason = "most of it changed" }
                    }
                }
            }
        }

        #if !os(WASI)
        if canScroll,
           fullReason != nil || (rects.count > 1 && ScrollDamage.possibleImageScroll(
                previous, instances, span: seen, size: size)),
           let candidate = ScrollDamage.plan(previous, instances, size: size,
                                             extraDirty: extra, scratch: &scrolling),
           fullReason != nil || candidate.drawsFewerPixels(than: rects) {
            scrolled = true
            let b = candidate.blit
            seen = PixelRect(b.dstX, b.dstY, b.dstX + b.width, b.dstY + b.height)
            return FrameImageDamagePlan(
                plan: .scrollBlit(blit: b, draw: candidate.draw, present: candidate.present),
                firstDirtyImage: firstForScroll
            )
        }
        #endif
        if let fullReason {
            return FrameImageDamagePlan(plan: .all(fullReason), firstDirtyImage: firstDirtyImage)
        }
        if !dirtySurfaces.isEmpty {
            for r in dirtySurfaces where r.x < r.z && r.y < r.w && r.x < size.0 && r.y < size.1 {
                let clipped = PixelRect(r.x, r.y, min(size.0, r.z), min(size.1, r.w))
                seen = seen.map { Self.joinRect($0, clipped) } ?? clipped
                rects.append(clipped)
            }
            rects = Self.finishRects(rects, size: size)
            if Self.tooLarge(rects, size: size) {
                return FrameImageDamagePlan(plan: .all("most of it changed"), firstDirtyImage: firstDirtyImage)
            }
        }
        if rects.isEmpty {
            syntheticPresent = true
            rects = [PixelRect(0, 0, 1, 1)]
        }
        let draw = rects.map { PixelRect($0.x, $0.y, $0.z - $0.x, $0.w - $0.y) }
        let present = rects.map {
            SIMD4<Int32>(Int32(bitPattern: $0.x), Int32(bitPattern: $0.y), Int32(bitPattern: $0.z), Int32(bitPattern: $0.w))
        }
        return FrameImageDamagePlan(plan: .part(draw: draw, present: present), firstDirtyImage: firstDirtyImage)
    }

    /// Computes changed `[x0, y0, x1, y1]` rectangles between `oldFull` and `newFull`, expanding
    /// any changed `KIND_LAYER` markers across their full clipped `KIND_LAYER..KIND_LAYER_END` scope
    /// (`window/surface/damage.rs::changed`, `#3079`).
    public static func changed(
        oldFull: [RenderInstance],
        newFull: [RenderInstance],
        size: (UInt32, UInt32),
        scratch: inout FrameDamageScratch,
        skipPrefix: Int = 0
    ) -> FrameDamageArea {
        changedWithOcclusion(old: oldFull, new: newFull, size: size, scratch: &scratch,
                             allowOcclusion: true, skipPrefix: skipPrefix).area
    }

    static func stepLayerStack(
        _ inst: RenderInstance,
        hash: UInt64,
        baseDepth: inout Int32,
        stack: inout [UInt64]
    ) {
        let k = inst.params.y
        if k == KIND_LAYER {
            stack.append(hash)
        } else if k == KIND_LAYER_END {
            if stack.popLast() == nil {
                baseDepth -= 1
            }
        }
    }

    static func expandChangedLayers(
        full: [RenderInstance],
        start: Int,
        hashes: [UInt64],
        counts: [UInt64: (Int32, Int)],
        size: (UInt32, UInt32),
        clipStack: inout [SIMD4<UInt32>],
        each: inout [SIMD4<UInt32>]
    ) -> Bool {
        var i = 0
        while i < hashes.count {
            let idx = start + i
            if full[idx].params.y == KIND_LAYER && (counts[hashes[i]]?.0 ?? 0) != 0 {
                guard let endIdx = pushLayerScopeBounds(
                    full: full,
                    begin: idx,
                    size: size,
                    clipStack: &clipStack,
                    each: &each
                ) else {
                    return false
                }
                i = max(0, (endIdx + 1) - start)
            } else {
                i += 1
            }
        }
        return true
    }

    private static func pushLayerScopeBounds(
        full: [RenderInstance],
        begin: Int,
        size: (UInt32, UInt32),
        clipStack: inout [SIMD4<UInt32>],
        each: inout [SIMD4<UInt32>]
    ) -> Int? {
        clipStack.removeAll(keepingCapacity: true)
        let outerClip = clipBounds(full[begin].clip, size: size)
        clipStack.append(outerClip)
        if let r = instanceBounds(full[begin], size: size).flatMap({ intersectRect($0, outerClip) }) {
            each.append(r)
        }
        if begin + 1 < full.count {
            for k in (begin + 1)..<full.count {
                let inst = full[k]
                let kind = inst.params.y
                if kind == KIND_LAYER {
                    let parentClip = clipStack[clipStack.count - 1]
                    let nextClip = intersectRect(parentClip, clipBounds(inst.clip, size: size)) ?? .zero
                    clipStack.append(nextClip)
                    if let r = instanceBounds(inst, size: size).flatMap({ intersectRect($0, nextClip) }) {
                        each.append(r)
                    }
                } else if kind == KIND_LAYER_END {
                    _ = clipStack.popLast()
                    if clipStack.isEmpty {
                        return k
                    }
                } else {
                    let activeClip = clipStack[clipStack.count - 1]
                    if let r = instanceBounds(inst, size: size).flatMap({ intersectRect($0, activeClip) }) {
                        each.append(r)
                    }
                }
            }
        }
        return nil
    }

    public static func clipBounds(_ c: SIMD4<Float>, size: (UInt32, UInt32)) -> SIMD4<UInt32> {
        guard c.z > c.x, c.w > c.y else { return .zero }
        let x0 = min(max(floorf(c.x - 1.0), 0.0), Float(size.0))
        let y0 = min(max(floorf(c.y - 1.0), 0.0), Float(size.1))
        let x1 = min(max(ceilf(c.z + 1.0), 0.0), Float(size.0))
        let y1 = min(max(ceilf(c.w + 1.0), 0.0), Float(size.1))
        guard x1 > x0 && y1 > y0 else { return .zero }
        // Float(UInt32.max) rounds to 2^32, one past the largest valid coordinate.
        return SIMD4<UInt32>(UInt32(x0), UInt32(y0),
                             UInt32(exactly: x1) ?? size.0, UInt32(exactly: y1) ?? size.1)
    }

    public static func intersectRect(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32>? {
        let r = SIMD4<UInt32>(max(a.x, b.x), max(a.y, b.y), min(a.z, b.z), min(a.w, b.w))
        return (r.z > r.x && r.w > r.y) ? r : nil
    }

    public static func instanceBounds(_ inst: RenderInstance, size: (UInt32, UInt32)) -> SIMD4<UInt32>? {
        guard inst.primitiveKind != nil, inst.clip.z > inst.clip.x, inst.clip.w > inst.clip.y,
              let b = inst.damageQuadBounds(), b.z > b.x && b.w > b.y else { return nil }
        return boundsFromQuad(b, clip: inst.clip, size: size)
    }

    static func boundsFromQuad(_ b: SIMD4<Float>, clip c: SIMD4<Float>, size: (UInt32, UInt32)) -> PixelRect? {
        guard b.z > b.x, b.w > b.y, c.z > c.x, c.w > c.y else { return nil }
        let x0 = max(floorf(max(b.x, c.x) - 1.0), 0.0)
        let y0 = max(floorf(max(b.y, c.y) - 1.0), 0.0)
        let x1 = min(ceilf(min(b.z, c.z) + 1.0), Float(size.0))
        let y1 = min(ceilf(min(b.w, c.w) + 1.0), Float(size.1))
        guard x1 > x0 && y1 > y0 else { return nil }
        return SIMD4<UInt32>(UInt32(x0), UInt32(y0),
                             UInt32(exactly: x1) ?? size.0, UInt32(exactly: y1) ?? size.1)
    }

    public static func gatherRects(_ input: [SIMD4<UInt32>]) -> [SIMD4<UInt32>] {
        var sorted = input
        sorted.sort { ($0.y, $0.x, $0.w, $0.z) < ($1.y, $1.x, $1.w, $1.z) }
        var rects: [SIMD4<UInt32>] = []
        rects.reserveCapacity(min(input.count, maxRects))
        for r in sorted {
            addRect(&rects, r)
        }
        return rects
    }

    public static func addRect(_ rects: inout [SIMD4<UInt32>], _ r: SIMD4<UInt32>) {
        insertMerged(r, into: &rects)
        limitRects(&rects)
    }

    @inline(__always)
    public static func nearRect(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> Bool {
        nearRect(a, b, margin: 16)
    }

    @inline(__always)
    public static func joinRect(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32> {
        SIMD4<UInt32>(min(a.x, b.x), min(a.y, b.y), max(a.z, b.z), max(a.w, b.w))
    }

    @inline(__always)
    public static func rectArea(_ r: SIMD4<UInt32>) -> UInt32 {
        (r.z &- r.x) &* (r.w &- r.y)
    }

    @inline(__always)
    public static func instancesBitEqual(_ a: RenderInstance, _ b: RenderInstance) -> Bool {
        var lhs = a
        var rhs = b
        return withUnsafeBytes(of: &lhs) { lb in
            withUnsafeBytes(of: &rhs) { rb in
                memcmp(lb.baseAddress!, rb.baseAddress!, MemoryLayout<RenderInstance>.size) == 0
            }
        }
    }

    @inline(__always)
    public static func instanceHash(_ inst: RenderInstance) -> UInt64 {
        var copy = inst
        return withUnsafeBytes(of: &copy) { raw in
            let words = raw.bindMemory(to: UInt32.self)
            var h: UInt64 = 0xcbf2_9ce4_8422_2325
            for w in words {
                h = (h ^ UInt64(w)) &* 0x0100_0000_01b3
            }
            // MurmurHash3 64-bit finalizer
            h ^= h >> 33
            h &*= 0xff51_afd7_ed55_8ccd
            h ^= h >> 33
            h &*= 0xc4ce_b9fe_1a85_ec53
            return h ^ (h >> 33)
        }
    }
}

/// Reason a loop-only or partial damage path declined and fell back to a whole frame.
public struct LoopDamageDecline: Error, Sendable, Equatable, CustomStringConvertible {
    public let reason: String

    public init(_ reason: String) {
        self.reason = reason
    }

    public var description: String { reason }
}

/// How a retained-frame damage pass updated the kept target (`crates/rune/src/render/damaged.rs::KeptDraw`).
public enum KeptDraw: Sendable, Equatable {
    /// Caught up the entire retained texture before copying/blitting into the drawable.
    case whole
    /// Cleared and redrew only the armed damage rectangles in the retained texture.
    case partial
}

/// Whether a partial-damage pass can clear a scissored rectangle in the retained texture to `clear`
/// (`crates/rune/src/render/damaged.rs::supports_clear`, `#3081`): opaque clears (`alpha == 1`)
/// and transparent black (`[0, 0, 0, 0]`) are supported; non-zero translucent clears decline.
@inline(__always)
public func supportsDamageClear(_ clear: SIMD4<Float>) -> Bool {
    clear.w == 1.0 || clear == .zero
}

/// Reference-shared per-rect culled instance runs (`Arc<Vec<Vec<Range<u32>>>>` in `29ffe62bb`).
public final class SharedDamageRuns: @unchecked Sendable {
    public let runs: [[Range<Int>]]
    public let layersReached: Bool

    // A row may be split at backdrop markers. Record the inherited scissor
    // by first instance so all rows sharing a run can use the same entry.
    let inlineClips: [Int: SIMD4<Int32>]

    public convenience init(runs: [[Range<Int>]], layersReached: Bool) {
        self.init(runs: runs, layersReached: layersReached, inlineClips: [:])
    }

    init(runs: [[Range<Int>]], layersReached: Bool, inlineClips: [Int: SIMD4<Int32>]) {
        self.inlineClips = inlineClips
        self.runs = runs
        self.layersReached = layersReached
    }
}

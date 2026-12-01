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
    private var isTouched: Bool = false

    public init() {}

    /// Marks the window as touched by input, resize, theme, fullscreen, or app wake so the next
    /// frame runs an ordinary full frame instead of a loop-only step.
    public mutating func touched() {
        isTouched = true
    }

    /// Returns `true` when nothing touched the window since the previous call, resetting the flag
    /// for the following frame.
    public mutating func onlyLoops() -> Bool {
        let wasTouched = isTouched
        isTouched = false
        return !wasTouched
    }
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

    public init() {}
}

/// Tracks instance-list damage across frames, including loop-only patching (`canPatchLoop`, `patched`)
/// and full layer-scope expansion for changed `KIND_LAYER` markers (`#3079`, `#3040`, `#3081`).
public struct FrameDamage: Sendable {
    public static let maxRects: Int = 4
    public static let mostShare: Float = 0.6
    public static let manyLimit: Int = 256

    private struct Shape: Equatable, Sendable {
        var width: UInt32
        var height: UInt32
        var clear: SIMD4<Float>
        var swap: UInt64
        var atlasResets: UInt64
    }

    private var last: [RenderInstance] = []
    private var shape: Shape?
    private var atlasRasterized: UInt64 = 0
    private var scratch = FrameDamageScratch()
    public private(set) var seen: SIMD4<UInt32>?

    public init() {}

    /// Marks the swapchain/surface as reset so the next frame draws whole (`Damage::reset`).
    public mutating func reset() {
        shape = nil
    }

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
        atlas: FrameDamageGlyphAtlas
    ) -> Result<Void, LoopDamageDecline> {
        if !current(size: size, clear: clear, swap: swap) {
            return .failure(LoopDamageDecline("a new swap chain"))
        }
        guard let shape,
              shape.atlasResets == atlas.resets,
              atlasRasterized == atlas.rasterized,
              !atlas.pendingFills else {
            return .failure(LoopDamageDecline("glyph atlas"))
        }
        if atlas.dirtyRows && !anyPatchedDiffers(instances: instances, patched: patched) {
            return .failure(LoopDamageDecline("glyph atlas"))
        }
        return .success(())
    }

    private func anyPatchedDiffers(instances: [RenderInstance], patched: [UInt32]) -> Bool {
        guard last.count == instances.count else { return false }
        return patched.contains { rawIdx in
            let idx = Int(rawIdx)
            guard idx < instances.count else { return false }
            return !Self.instancesBitEqual(last[idx], instances[idx])
        }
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
        inPlace: Bool = true,
        forceWholeFrames: Bool? = nil
    ) -> FrameDamagePlan {
        if size.0 == 0 || size.1 == 0 {
            shape = nil
            return .all("empty")
        }
        let nextShape = Shape(width: size.0, height: size.1, clear: clear, swap: swap, atlasResets: atlas.resets)
        let prevShape = shape
        let prevRasterized = atlasRasterized
        let wholeEnv = forceWholeFrames ?? (ProcessInfo.processInfo.environment["RUNE_WHOLE_FRAMES"] == "1")
        let glyphRefill = atlas.pendingFills && atlas.rasterized == prevRasterized

        let now: FrameDamageArea
        let why: String
        if !(inPlace && !wholeEnv) {
            now = .all
            why = "not in place"
        } else if clear.w != 1.0 {
            now = .all
            why = "translucent clear"
        } else if prevShape?.width != size.0 || prevShape?.height != size.1 || prevShape?.clear != clear || prevShape?.swap != swap {
            now = .all
            why = "new size, colour or swap chain"
        } else if prevShape?.atlasResets != atlas.resets {
            now = .all
            why = "glyph atlas reset"
        } else if glyphRefill {
            now = .all
            why = "glyph atlas fill"
        } else {
            let diffArea = Self.changed(oldFull: last, newFull: instances, size: size, scratch: &scratch)
            switch diffArea {
            case .rects(let r):
                seen = r.reduce(nil) { acc, next in acc.map { Self.joinRect($0, next) } ?? next }
                if r.isEmpty && (atlas.dirtyRows || atlas.pendingFills || atlas.rasterized != prevRasterized) {
                    now = .all
                    why = "glyph atlas"
                } else {
                    let covered = r.reduce(UInt64(0)) { $0 + UInt64(Self.rectArea($1)) }
                    let total = Float(UInt64(size.0) * UInt64(size.1))
                    if Float(covered) > Self.mostShare * total {
                        now = .all
                        why = "most of it changed"
                    } else {
                        now = .rects(r)
                        why = ""
                    }
                }
            case .all:
                seen = nil
                now = .all
                why = "reordered"
            case .many:
                seen = nil
                now = .all
                why = "many changed"
            }
        }

        last = instances
        shape = nextShape
        atlasRasterized = atlas.rasterized

        switch now {
        case .all, .many:
            return .all(why)
        case .rects(let r) where r.isEmpty:
            return .part(draw: [SIMD4<UInt32>(0, 0, 1, 1)], present: [SIMD4<Int32>(0, 0, 1, 1)])
        case .rects(let r):
            let draw = r.map { SIMD4<UInt32>($0.x, $0.y, $0.z - $0.x, $0.w - $0.y) }
            let present = r.map { SIMD4<Int32>(Int32($0.x), Int32($0.y), Int32($0.z), Int32($0.w)) }
            return .part(draw: draw, present: present)
        }
    }

    /// Computes changed `[x0, y0, x1, y1]` rectangles between `oldFull` and `newFull`, expanding
    /// any changed `KIND_LAYER` markers across their full clipped `KIND_LAYER..KIND_LAYER_END` scope
    /// (`window/surface/damage.rs::changed`, `#3079`).
    public static func changed(
        oldFull: [RenderInstance],
        newFull: [RenderInstance],
        size: (UInt32, UInt32),
        scratch s: inout FrameDamageScratch
    ) -> FrameDamageArea {
        let minLen = min(oldFull.count, newFull.count)
        var start = 0
        while start < minLen && instancesBitEqual(oldFull[start], newFull[start]) {
            start += 1
        }
        var end = 0
        let maxSuffix = min(oldFull.count - start, newFull.count - start)
        while end < maxSuffix
            && instancesBitEqual(oldFull[oldFull.count - 1 - end], newFull[newFull.count - 1 - end])
        {
            end += 1
        }
        let oldEnd = oldFull.count - end
        let newEnd = newFull.count - end
        let oldCount = oldEnd - start
        let newCount = newEnd - start

        s.counts.removeAll(keepingCapacity: true)
        s.oldHashes.removeAll(keepingCapacity: true)
        s.oldHashes.reserveCapacity(oldCount)
        s.newHashes.removeAll(keepingCapacity: true)
        s.newHashes.reserveCapacity(newCount)

        for idx in start..<oldEnd {
            s.oldHashes.append(instanceHash(oldFull[idx]))
        }
        for idx in start..<newEnd {
            s.newHashes.append(instanceHash(newFull[idx]))
        }

        var hasLayer = false
        for i in 0..<oldCount {
            let k = oldFull[start + i].params.y
            if k == KIND_LAYER || k == KIND_LAYER_END { hasLayer = true }
            let h = s.oldHashes[i]
            if var entry = s.counts[h] {
                entry.0 += 1
                s.counts[h] = entry
            } else {
                s.counts[h] = (1, i)
            }
        }

        var added = 0
        for i in 0..<newCount {
            let k = newFull[start + i].params.y
            if k == KIND_LAYER || k == KIND_LAYER_END { hasLayer = true }
            let h = s.newHashes[i]
            if var entry = s.counts[h] {
                entry.0 -= 1
                if entry.0 < 0 { added += 1 }
                s.counts[h] = entry
            } else {
                s.counts[h] = (-1, oldCount + i)
                added += 1
            }
            if added > manyLimit { return .many }
        }

        s.each.removeAll(keepingCapacity: true)
        if !hasLayer {
            var j = 0
            for h in s.oldHashes {
                if (s.counts[h]?.0 ?? 0) != 0 { continue }
                if j < newCount && s.newHashes[j] == h { j += 1; continue }
                while j < newCount && (s.counts[s.newHashes[j]]?.0 ?? 0) != 0 { j += 1 }
                if j >= newCount || s.newHashes[j] != h { return .all }
                j += 1
            }
            if j < newCount {
                for k in j..<newCount {
                    if (s.counts[s.newHashes[k]]?.0 ?? 0) == 0 { return .all }
                }
            }
        } else {
            s.oldLayers.removeAll(keepingCapacity: true)
            s.newLayers.removeAll(keepingCapacity: true)
            var oldBase: Int32 = 0
            var newBase: Int32 = 0
            var j = 0
            for i in 0..<oldCount {
                let h = s.oldHashes[i]
                let oldInst = oldFull[start + i]
                if (s.counts[h]?.0 ?? 0) != 0 {
                    stepLayerStack(oldInst, hash: h, baseDepth: &oldBase, stack: &s.oldLayers)
                    continue
                }
                while j < newCount && (s.counts[s.newHashes[j]]?.0 ?? 0) != 0 {
                    stepLayerStack(newFull[start + j], hash: s.newHashes[j], baseDepth: &newBase, stack: &s.newLayers)
                    j += 1
                }
                if j >= newCount || s.newHashes[j] != h { return .all }
                if oldBase != newBase || s.oldLayers != s.newLayers {
                    if let r = instanceBounds(oldInst, size: size) {
                        s.each.append(r)
                    }
                }
                stepLayerStack(oldInst, hash: h, baseDepth: &oldBase, stack: &s.oldLayers)
                stepLayerStack(newFull[start + j], hash: s.newHashes[j], baseDepth: &newBase, stack: &s.newLayers)
                j += 1
            }
            if j < newCount {
                for k in j..<newCount {
                    let h = s.newHashes[k]
                    if (s.counts[h]?.0 ?? 0) == 0 { return .all }
                    stepLayerStack(newFull[start + k], hash: h, baseDepth: &newBase, stack: &s.newLayers)
                }
            }
            if oldBase != newBase
                || (s.oldLayers != s.newLayers
                    && s.oldLayers.allSatisfy { (s.counts[$0]?.0 ?? 0) == 0 }
                    && s.newLayers.allSatisfy { (s.counts[$0]?.0 ?? 0) == 0 })
            {
                return .all
            }
        }

        for (_, value) in s.counts where value.0 != 0 {
            let at = value.1
            let inst = at < oldCount ? oldFull[start + at] : newFull[start + (at - oldCount)]
            if inst.params.y == KIND_LAYER { continue }
            if let r = instanceBounds(inst, size: size) {
                s.each.append(r)
            }
        }

        if hasLayer {
            let oldOk = expandChangedLayers(
                full: oldFull,
                start: start,
                hashes: s.oldHashes,
                counts: s.counts,
                size: size,
                clipStack: &s.clipStack,
                each: &s.each
            )
            let newOk = oldOk && expandChangedLayers(
                full: newFull,
                start: start,
                hashes: s.newHashes,
                counts: s.counts,
                size: size,
                clipStack: &s.clipStack,
                each: &s.each
            )
            if !newOk {
                return .all
            }
        }

        if s.each.count > 256,
           let all = s.each.reduce(nil as SIMD4<UInt32>?, { acc, r in acc.map { joinRect($0, r) } ?? r }),
           Float(rectArea(all)) > mostShare * Float(UInt64(size.0) * UInt64(size.1))
        {
            return .rects([all])
        }

        s.each.sort { ($0.y, $0.x) < ($1.y, $1.x) }
        var rects: [SIMD4<UInt32>] = []
        for r in s.each {
            addRect(&rects, r)
        }
        return .rects(rects)
    }

    private static func stepLayerStack(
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

    private static func expandChangedLayers(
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
        let x0 = min(max(floorf(c.x - 1.0), 0.0), Float(size.0))
        let y0 = min(max(floorf(c.y - 1.0), 0.0), Float(size.1))
        let x1 = min(max(ceilf(c.z + 1.0), 0.0), Float(size.0))
        let y1 = min(max(ceilf(c.w + 1.0), 0.0), Float(size.1))
        guard x1 > x0 && y1 > y0 else { return .zero }
        return SIMD4<UInt32>(UInt32(x0), UInt32(y0), UInt32(x1), UInt32(y1))
    }

    public static func intersectRect(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> SIMD4<UInt32>? {
        let r = SIMD4<UInt32>(max(a.x, b.x), max(a.y, b.y), min(a.z, b.z), min(a.w, b.w))
        return (r.z > r.x && r.w > r.y) ? r : nil
    }

    public static func instanceBounds(_ inst: RenderInstance, size: (UInt32, UInt32)) -> SIMD4<UInt32>? {
        guard let b = inst.damageQuadBounds(), b.z > b.x && b.w > b.y else { return nil }
        let c = inst.clip
        let x0 = max(floorf(max(b.x, c.x) - 1.0), 0.0)
        let y0 = max(floorf(max(b.y, c.y) - 1.0), 0.0)
        let x1 = min(ceilf(min(b.z, c.z) + 1.0), Float(size.0))
        let y1 = min(ceilf(min(b.w, c.w) + 1.0), Float(size.1))
        guard x1 > x0 && y1 > y0 else { return nil }
        return SIMD4<UInt32>(UInt32(x0), UInt32(y0), UInt32(x1), UInt32(y1))
    }

    public static func gatherRects(_ input: [SIMD4<UInt32>]) -> [SIMD4<UInt32>] {
        var sorted = input
        sorted.sort { ($0.y, $0.x) < ($1.y, $1.x) }
        var rects: [SIMD4<UInt32>] = []
        for r in sorted {
            addRect(&rects, r)
        }
        return rects
    }

    public static func addRect(_ rects: inout [SIMD4<UInt32>], _ r: SIMD4<UInt32>) {
        if let idx = rects.firstIndex(where: { nearRect($0, r) }) {
            let existing = rects.remove(at: idx)
            addRect(&rects, joinRect(existing, r))
            return
        }
        if rects.count < maxRects {
            rects.append(r)
            return
        }
        var bestIdx = 0
        var bestGrow = UInt64.max
        for i in rects.indices {
            let grow = UInt64(rectArea(joinRect(rects[i], r))) - UInt64(rectArea(rects[i]))
            if grow < bestGrow {
                bestGrow = grow
                bestIdx = i
            }
        }
        let existing = rects.remove(at: bestIdx)
        addRect(&rects, joinRect(existing, r))
    }

    @inline(__always)
    public static func nearRect(_ a: SIMD4<UInt32>, _ b: SIMD4<UInt32>) -> Bool {
        UInt64(a.x) <= UInt64(b.z) + 16
            && UInt64(b.x) <= UInt64(a.z) + 16
            && UInt64(a.y) <= UInt64(b.w) + 16
            && UInt64(b.y) <= UInt64(a.w) + 16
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

    public init(runs: [[Range<Int>]], layersReached: Bool) {
        self.runs = runs
        self.layersReached = layersReached
    }
}

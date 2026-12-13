import Foundation
import RuneMotion
import RuneRef

/// Geometry shared by the native presenter and the retained GPU painter.
/// Rectangles are [x, y, width, height] measured in device pixels.
struct HostDotCycleDraw: Equatable, Sendable {
    var id: NodeId
    var rect: SIMD4<Float>
    var clip: SIMD4<Float>
    var opacity: Float
    var continuous: Bool
    var mirrorX: Bool
    var spec: DotCycle

    func points(scale: Float) -> (rect: SIMD4<Double>, clip: SIMD4<Double>) {
        let s = Double(max(0.001, scale))
        return (SIMD4<Double>(rect) / s, SIMD4<Double>(clip) / s)
    }

    /// Keep the first keyframe in the past across late mounts and clock resets.
    static func phaseBeginTime(epoch: Double, mediaNow: Double, period: Double, phase: Double) -> Double {
        let turns = floor((mediaNow - epoch) / period - phase)
        return epoch + (phase + turns - 1) * period
    }
}

extension DotCycleDot {
    func sampledOpacity(at clock: Double, reduced: Bool) -> Float {
        let value: Float
        if let cycle {
            value = reduced ? cycle.still : cycle.sample(at: clock)
        } else {
            value = still
        }
        return value.isFinite ? min(1, max(0, value)) : 0
    }
}

extension DotCycle {
    /// Core Animation accepts fully transparent keyframes. GPU retention also
    /// requires every mark to survive the draw list's alpha cull at every time.
    var validHostAnimation: Bool {
        guard view.isFinite, view > 0, !dots.isEmpty else { return false }
        var animated = false
        for dot in dots {
            guard dot.x.isFinite && dot.y.isFinite && dot.size.isFinite && dot.size > 0,
                  dot.radius.isFinite && dot.radius >= 0 && dot.still.isFinite else { return false }
            guard let cycle = dot.cycle else { continue }
            guard cycle.period.isFinite && cycle.period > 0 && cycle.phase.isFinite,
                  !cycle.stops.isEmpty else { return false }
            var previous: Float = 0
            for stop in cycle.stops {
                guard stop.fraction >= previous && stop.fraction <= 1,
                      stop.opacity >= 0 && stop.opacity <= 1 else { return false }
                previous = stop.fraction
            }
            animated = true
        }
        return animated
    }

    func emittedStably(scale: Float) -> Bool {
        guard view.isFinite, view > 0, !dots.isEmpty, color.a > 0, scale > 0 else { return false }
        return dots.allSatisfy { dot in
            guard dot.size.isFinite && dot.size > 0 && dot.x.isFinite && dot.y.isFinite else { return false }
            let threshold: Float = 0.0005 + 1e-6
            if let cycle = dot.cycle {
                guard !cycle.stops.isEmpty, cycle.period.isFinite, cycle.period > 0, cycle.phase.isFinite else {
                    return false
                }
                var previous = -Float.infinity
                for stop in cycle.stops {
                    guard stop.fraction.isFinite, stop.fraction >= previous,
                          stop.opacity > 0.001, stop.opacity <= 1,
                          color.a * scale * stop.opacity > threshold else { return false }
                    previous = stop.fraction
                }
                return true
            }
            return dot.still.isFinite && color.a * scale * min(1, max(0, dot.still)) > threshold
        }
    }
}

/// A retained placement never stores an absolute window origin, clip or time.
/// A translated subtree reuses the dot geometry and re-samples the current ink.
struct DotCycleLayout: Equatable {
    struct Quad: Equatable {
        var source: Int
        var offset: SIMD4<Float>
        var radius: Float
    }

    var spec: DotCycle
    var size: SIMD2<Float>
    var mirrorX: Bool
    var continuous: Bool
    var quads: [Quad]

    init(_ spec: DotCycle, size: SIMD2<Float>, mirrorX: Bool, continuous: Bool) {
        self.spec = spec
        self.size = size
        self.mirrorX = mirrorX
        self.continuous = continuous
        self.quads = []
        guard spec.view.isFinite, spec.view > 0, size.x > 0, size.y > 0 else { return }
        let ux = size.x / spec.view, uy = size.y / spec.view
        guard ux.isFinite, uy.isFinite else { return }
        quads.reserveCapacity(spec.dots.count)
        for (i, dot) in spec.dots.enumerated() {
            let width = dot.size * ux, height = dot.size * uy
            let x = (mirrorX ? spec.view - dot.x - dot.size : dot.x) * ux
            let y = dot.y * uy
            guard width > 0, height > 0, width.isFinite, height.isFinite, x.isFinite, y.isFinite else { continue }
            let raw = dot.radius * min(ux, uy)
            let radius = raw.isFinite ? max(raw, 0) : 0
            quads.append(Quad(source: i, offset: SIMD4(x, y, width, height), radius: continuous ? -radius : radius))
        }
    }

    func matches(_ other: DotCycle, size: SIMD2<Float>, mirrorX: Bool, continuous: Bool) -> Bool {
        self.size == size && self.mirrorX == mirrorX && self.continuous == continuous && spec == other
    }

    func emit(at rect: SIMD4<Float>, opacity: Float, srgb: Bool, clip: SIMD4<Float>,
              fade: SIMD4<UInt32>, clock: Double, reduced: Bool, into instances: inout [RenderInstance]) {
        let translation = SIMD4<Float>(rect.x, rect.y, 0, 0)
        let sample = spec.sampleClock(clock)
        for quad in quads {
            let alpha = opacity * spec.dots[quad.source].sampledOpacity(at: sample, reduced: reduced)
            guard spec.color.a * alpha > 0.0005 else { continue }
            instances.append(RenderInstance(
                rect: quad.offset + translation, radii: SIMD4(repeating: quad.radius),
                fill: plainFill(spec.color, opacity: alpha, srgb: srgb), border: .zero,
                params: SIMD4(0, KIND_RECT, 0, alpha), uv: .zero, clip: clip, fade: fade
            ))
        }
    }
}

/// One contiguous range per animated leaf. Each tick validates every slot
/// before writing any instance, so a stale frame cannot be partially patched.
struct DotCycleSlot {
    var first: Int
    var firstRect: SIMD4<Float>
    var spec: DotCycle
    var opacity: Float
    var srgb: Bool
    var sampledClockBits: UInt64
    var reducedMotion: Bool

    func matchesSample(at clock: Double, reducedMotion: Bool) -> Bool {
        self.reducedMotion == reducedMotion &&
            (spec.held(reducedMotion) || sampledClockBits == spec.sampleClock(clock).bitPattern)
    }

    func samePaintedSample(as other: Self, at clock: Double, reducedMotion: Bool) -> Bool {
        first == other.first && firstRect == other.firstRect && spec == other.spec &&
            opacity.bitPattern == other.opacity.bitPattern && srgb == other.srgb &&
            matchesSample(at: clock, reducedMotion: reducedMotion) &&
            other.matchesSample(at: clock, reducedMotion: reducedMotion)
    }

    var span: Range<Int> { first..<(first + spec.dots.count) }

    func holds(_ instances: [RenderInstance]) -> Bool {
        !spec.dots.isEmpty && first >= 0 && span.upperBound <= instances.count &&
            instances[first].rect == firstRect && span.allSatisfy { instances[$0].params.y == KIND_RECT }
    }

    mutating func apply(at clock: Double, reducedMotion: Bool, instances: inout [RenderInstance]) {
        let sample = spec.sampleClock(clock)
        sampledClockBits = sample.bitPattern
        self.reducedMotion = reducedMotion
        for (offset, dot) in spec.dots.enumerated() {
            let alpha = opacity * dot.sampledOpacity(at: sample, reduced: spec.held(reducedMotion))
            instances[first + offset].fill = plainFill(spec.color, opacity: alpha, srgb: srgb)
            instances[first + offset].params.w = alpha
        }
    }
}

private struct DotCycleCandidate {
    var draw: HostDotCycleDraw
    var after: Int
    var mark: UInt32
    var contentClip: SIMD4<Float>
    var precedingCaptures: Int
    var baseAt: Int?
    var retainedSlot = 0

    private func overlaps(_ edges: SIMD4<Float>, clip: SIMD4<Float>) -> Bool {
        let c = draw.clip
        return min(edges.z, clip.z) > c.x && max(edges.x, clip.x) < c.x + c.z &&
            min(edges.w, clip.w) > c.y && max(edges.y, clip.y) < c.y + c.w
    }

    func overlapped(instances: [RenderInstance], surfaces: [SurfaceDraw]) -> Bool {
        for q in instances[after...] {
            if q.params.y == KIND_LAYER_END { continue }
            if q.params.y == KIND_LAYER {
                if q.params.x == 0, q.params.z == 0, q.params.w == 0,
                   q.border.y == 0, q.radii == .zero { continue }
                if overlaps(q.clip, clip: q.clip) { return true }
                continue
            }
            let edges: SIMD4<Float>
            if q.params.y == KIND_RECT, q.params.z == 0, q.uv == .zero {
                edges = SIMD4(q.rect.x, q.rect.y, q.rect.x + q.rect.z, q.rect.y + q.rect.w)
            } else if let bounds = q.damageQuadBounds() {
                edges = bounds
            } else { continue }
            if overlaps(edges, clip: q.clip) { return true }
        }
        for s in surfaces where Int(s.beforeInstance) >= after {
            let r = s.rect
            if overlaps(SIMD4(r.x, r.y, r.x + r.z, r.y + r.w), clip: s.clip) { return true }
        }
        return false
    }
}

struct DotCyclePaintState {
    var nativeRequested = false
    var nativeAvailable = false
    var hostDraws: [HostDotCycleDraw] = []
    fileprivate var candidates: [DotCycleCandidate] = []
    var slots: [DotCycleSlot] = []
    var waking = 0
    var kept: [NodeId: DotCycleLayout] = [:]
    var nextKept: [NodeId: DotCycleLayout] = [:]

    mutating func begin(native: Bool) {
        nativeAvailable = native
        hostDraws.removeAll(keepingCapacity: true)
        candidates.removeAll(keepingCapacity: true)
        slots.removeAll(keepingCapacity: true)
        waking = 0
    }

    /// A candidate sits between draws. Two captured layers can both
    /// disappear into the same base index, so remember its capture order
    /// independently of the post-extraction instance index.
    mutating func applyRetainedExtraction(_ extraction: RetainedExtraction, bridge: PresentBridge) {
        for i in candidates.indices {
            let before = extraction.spans.prefix(candidates[i].precedingCaptures)
            let slot = before.reduce(0) { $0 + ($1.retained ? 1 : 0) }
            let base = candidates[i].after + before.reduce(0) { $0 + $1.base.count - $1.raw.count }
            candidates[i].retainedSlot = slot
            candidates[i].baseAt = base
            candidates[i].after = bridge.compositedOffsetForCapture(base, retainedSlot: slot)
        }
    }

    mutating func finishKeep() {
        swap(&kept, &nextKept)
        nextKept.removeAll(keepingCapacity: !kept.isEmpty)
    }

    mutating func trim() {
        if slots.isEmpty { slots = [] }
        if candidates.isEmpty { candidates = [] }
        if hostDraws.isEmpty { hostDraws = [] }
        nextKept = [:]
        if kept.isEmpty { kept = [:] }
    }
}

protocol NativeDotCycleRuntime: AnyObject {
    var nativeDotCycles: Bool { get set }
    var hostDotCycles: [HostDotCycleDraw] { get }
}

extension Runtime: NativeDotCycleRuntime {
    var nativeDotCycles: Bool {
        get { dotPaint.nativeRequested }
        set { dotPaint.nativeRequested = newValue }
    }
    var hostDotCycles: [HostDotCycleDraw] { dotPaint.hostDraws }
}

extension Runtime {
    func beginDotCyclePaint(publish: Bool, freshRaster: Bool) {
        let native = nativeDotCycles && publish && !freshRaster && liveVisible &&
            cxSettings.viewTimeScale > 0 && srgbBlend && activeTextFlights.isEmpty &&
            !isTracing && !RasterCheck.enabled && !hasPendingFrameCaptures && !hasPendingSubtreeCaptures
            && !hasPendingAfterPresented && !hasAfterPresentedAnswers
        dotPaint.begin(native: native)
    }

    private func scheduleDots(_ spec: DotCycle, node: NodeId) {
        if let interval = spec.frameInterval() {
            let due = currentTime + interval
            activePaintedLoopWake = min(activePaintedLoopWake ?? due, due)
        } else if cxSettings.viewTimeScale > 0, scene.store.nodeTimeScale(node) > 0 {
            activePaintedLoopsAnimating = true
        }
    }

    private func recordDotCycle(_ spec: DotCycle, node: NodeId, opacity: Float, first: Int, steppable: Bool,
                                instances: [RenderInstance]) {
        scheduleDots(spec, node: node)
        dotPaint.waking += 1
        guard steppable, instances.indices.contains(first) else { return }
        dotPaint.slots.append(DotCycleSlot(first: first, firstRect: instances[first].rect,
                                          spec: spec, opacity: opacity, srgb: srgbBlend,
                                                   sampledClockBits: spec.sampleClock(currentTime).bitPattern,
                                                   reducedMotion: reducedMotion))
        if let interval = spec.frameInterval() { cyclePaint.recordInterval(interval) }
    }

    private func inDotCache(_ id: NodeId) -> Bool {
        var item = nodeIndexById[id]
        while let idx = item, flatNodes.indices.contains(idx) {
            let node = flatNodes[idx]
            if node.el.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool == true { return true }
            item = node.parentIndex
        }
        return false
    }

    /// A host layer cannot participate in the blending or filtering inside
    /// an open isolation scope. This scan is only needed by the native host.
    private func inOpenDotLayer(_ instances: [RenderInstance]) -> Bool {
        var depth = 0
        for q in instances.reversed() {
            if q.params.y == KIND_LAYER_END { depth += 1 }
            if q.params.y == KIND_LAYER {
                if depth == 0 { return true }
                depth -= 1
            }
        }
        return false
    }

    @inline(never)
    func paintDotCycle(
        _ spec: DotCycle, node: NodeId, path: String, rect: SIMD4<Float>, clip: SIMD4<Float>, fade: SIMD4<UInt32>,
        viewport: SIMD2<Float>, continuous: Bool, mirrorX: Bool, opacity: Float, baseOpacity: Float,
        exiting: Bool, transformed: Bool, filtered: Bool, isolated: Bool, cache: Bool,
        nativeSafe: Bool, retain: Bool, mark: UInt32, instances: inout [RenderInstance], marks: inout [UInt32]
    ) {
        guard spec.view.isFinite, spec.view > 0, rect.z > 0, rect.w > 0, spec.color.a > 0 else { return }
        let left = max(0, max(clip.x, rect.x)), top = max(0, max(clip.y, rect.y))
        let right = min(viewport.x, min(clip.z, rect.x + rect.z))
        let bottom = min(viewport.y, min(clip.w, rect.y + rect.w))
        let visible = right > left && bottom > top
        let wakes = !spec.held(reducedMotion) && !exiting && liveVisible && baseOpacity >= 1.0 / 255.0 &&
            visible && spec.hasAnimatedDots
        if dotPaint.nativeAvailable && nativeSafe && wakes && !transformed && !filtered && !isolated && !cache,
           presentBridge?.openCapture == nil, !hasManualRetainedLayers,
           opacity >= 0.9999, baseOpacity >= 0.9999, fade == .zero,
           scene.store.nodeTimeScale(node) > 0, activeModalPath == nil || modalMemberPaths.contains(path),
           !inDotCache(node), !inOpenDotLayer(instances), spec.validHostAnimation {
            let draw = HostDotCycleDraw(
                id: node, rect: rect, clip: SIMD4(left, top, right - left, bottom - top),
                opacity: 1, continuous: continuous, mirrorX: mirrorX, spec: spec)
            dotPaint.candidates.append(DotCycleCandidate(draw: draw, after: instances.count, mark: mark,
                contentClip: clip, precedingCaptures: retainedPaint?.pending.count ?? 0))
            return
        }

        let size = SIMD2(rect.z, rect.w)
        let stable = !filtered && spec.emittedStably(scale: opacity)
        let layout: DotCycleLayout
        if retain && stable, let kept = dotPaint.kept[node],
           kept.matches(spec, size: size, mirrorX: mirrorX, continuous: continuous) {
            paintKeepLastKept += 1
            layout = kept
            #if DEBUG
            if verifyPaintKeep, kept != DotCycleLayout(spec, size: size, mirrorX: mirrorX, continuous: continuous) {
                paintKeepMismatch(node, "dot cycle")
            }
            #endif
        } else {
            if retain { paintKeepLastMisses += 1 }
            layout = DotCycleLayout(spec, size: size, mirrorX: mirrorX, continuous: continuous)
        }
        let first = instances.count
        layout.emit(at: rect, opacity: opacity, srgb: srgbBlend, clip: clip, fade: fade,
                    clock: currentTime, reduced: spec.held(reducedMotion), into: &instances)
        let count = instances.count - first
        marks.append(contentsOf: repeatElement(mark, count: count))
        let complete = stable && count == spec.dots.count
        if retain && complete { dotPaint.nextKept[node] = layout }
        guard wakes else { return }
        let steppable = complete && !cache && !isolated && !transformed && cyclePaint.openSlideIndex == nil
        recordDotCycle(spec, node: node, opacity: opacity, first: first, steppable: steppable, instances: instances)
    }

    /// Evaluate occlusion in final paint order. A fallback is inserted at its
    /// original position after atlas fixups. Rebase every remaining index owner.
    @inline(never)
    func resolveHostDotCycles(
        instances: inout [RenderInstance], marks: inout [UInt32], surfaces: inout [SurfaceDraw],
        elidedLayers: inout [(index: Int, node: UInt64, signature: UInt64)]
    ) {
        guard !dotPaint.candidates.isEmpty else { return }
        for candidate in dotPaint.candidates.reversed() {
            let draw = candidate.draw
            guard hasBusyRetainedLayers || candidate.overlapped(instances: instances, surfaces: surfaces) else {
                dotPaint.hostDraws.append(draw)
                continue
            }
            let layout = DotCycleLayout(draw.spec, size: SIMD2(draw.rect.z, draw.rect.w),
                                        mirrorX: draw.mirrorX, continuous: draw.continuous)
            var dots: [RenderInstance] = []
            layout.emit(at: draw.rect, opacity: draw.opacity, srgb: srgbBlend, clip: candidate.contentClip,
                        fade: .zero, clock: currentTime, reduced: false, into: &dots)
            let i = candidate.after
            if !dots.isEmpty {
                instances.insert(contentsOf: dots, at: i)
                if marks.count < i { marks.append(contentsOf: repeatElement(0, count: i - marks.count)) }
                marks.insert(contentsOf: repeatElement(candidate.mark, count: dots.count), at: i)
                for j in surfaces.indices where surfaces[j].beforeInstance >= UInt32(i) {
                    surfaces[j].beforeInstance += UInt32(dots.count)
                }
                for j in elidedLayers.indices where elidedLayers[j].index >= i { elidedLayers[j].index += dots.count }
                if let base = candidate.baseAt, let bridge = presentBridge, bridge.hasBaseStream {
                    bridge.insertBaseInstancesAtCapture(baseAt: base, retainedSlot: candidate.retainedSlot,
                                                        newSlice: dots, mark: candidate.mark)
                    if let paint = retainedPaint {
                        for j in paint.baseElidedSlots.indices where Int(paint.baseElidedSlots[j]) >= base {
                            paint.baseElidedSlots[j] &+= UInt32(clamping: dots.count)
                        }
                    }
                } else {
                    shiftRetainedDotInsertion(at: i, count: dots.count)
                }
                cyclePaint.shiftForDotInsertion(at: i, count: dots.count)
                for j in dotPaint.slots.indices where dotPaint.slots[j].first >= i { dotPaint.slots[j].first += dots.count }
            }
            let stable = dots.count == draw.spec.dots.count && draw.spec.emittedStably(scale: draw.opacity)
            recordDotCycle(draw.spec, node: draw.id, opacity: draw.opacity, first: i,
                           steppable: stable, instances: instances)
        }
        dotPaint.hostDraws.reverse()
        dotPaint.candidates.removeAll(keepingCapacity: true)
    }

    @inline(never)
    func emitReferenceDots(
        _ spec: DotCycle, node: NodeId, rect: SIMD4<Float>, clip: SIMD4<Float>,
        opacity: Float, baseOpacity: Float, exiting: Bool, continuous: Bool, mirrorX: Bool,
        append: (Primitive) -> Void
    ) {
        guard spec.view.isFinite, spec.view > 0, rect.z > 0, rect.w > 0, spec.color.a > 0 else { return }
        let layout = DotCycleLayout(spec, size: SIMD2(rect.z, rect.w), mirrorX: mirrorX, continuous: continuous)
        let translation = SIMD4<Float>(rect.x, rect.y, 0, 0)
        let sample = spec.sampleClock(currentTime)
        for quad in layout.quads {
            let alpha = opacity * spec.dots[quad.source].sampledOpacity(at: sample, reduced: spec.held(reducedMotion))
            if spec.color.a * alpha <= 0.0005 { continue }
            append(.roundedRect(rect: quad.offset + translation, radii: SIMD4(repeating: quad.radius),
                                fill: spec.color.scaleAlpha(alpha).simd4(srgb: srgbBlend), clip: clip))
        }
        if liveVisible && !spec.held(reducedMotion) && !exiting && baseOpacity >= 1.0 / 255.0 && spec.hasAnimatedDots &&
            rect.x < clip.x + clip.z && rect.y < clip.y + clip.w && rect.x + rect.z > clip.x && rect.y + rect.w > clip.y {
            scheduleDots(spec, node: node)
        }
    }
}

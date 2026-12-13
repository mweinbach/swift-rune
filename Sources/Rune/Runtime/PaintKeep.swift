import Foundation
#if os(Android)
import Android
#endif
import RuneMotion
import RuneRef

// =============================================================================
// PaintKeep & Scroll-Shift Subtree Reuse (`paint/keep.rs`, `paint/shift.rs`)
// Commits `b5aa2ce22`, `f3713f11d`, `af40644a8`, `0657fdad8`
// =============================================================================

/// Bitflags carried on `ShiftRec` to decide and execute scroll-translated subtree reuse.
public struct PaintShiftFlags: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    // Callers that supply the original byte-sized masks can continue to do so.
    public init<Word: UnsignedInteger>(rawValue: Word) { self.rawValue = UInt16(rawValue) }

    public static let anySeen    = PaintShiftFlags(rawValue: 1 << 0)
    public static let shiftVis   = PaintShiftFlags(rawValue: 1 << 1)
    public static let shiftOff   = PaintShiftFlags(rawValue: 1 << 2)
    public static let innerClip  = PaintShiftFlags(rawValue: 1 << 3)
    public static let innerHover = PaintShiftFlags(rawValue: 1 << 4)
    public static let clipHit    = PaintShiftFlags(rawValue: 1 << 5)
    public static let hasHit     = PaintShiftFlags(rawValue: 1 << 6)
    public static let hasLayer   = PaintShiftFlags(rawValue: 1 << 7)
    public static let innerRound = PaintShiftFlags(rawValue: 1 << 8)
    public static let hasTextFade = PaintShiftFlags(rawValue: 1 << 9)
    public static let selfLayer = PaintShiftFlags(rawValue: 1 << 10)
    public static let innerGroupHidden = PaintShiftFlags(rawValue: 1 << 11)
}

/// The hot fields fit in 56 bytes. Secondary ranges live in a compact
/// copy-on-write buffer so a standalone record keeps Swift value semantics.
public struct PaintRec: Sendable, Equatable {
    public var id: NodeId
    public var epoch: UInt32
    public var up: UInt32
    public var own: UInt64
    public var inh: UInt64
    public var end: UInt32
    public var inst: (UInt32, UInt32)
    public var keep: Bool
    var captureSlot: UInt8 = 0
    private var flags: UInt8 = 0
    private var mask: UInt8 = 0
    private var extras: [SIMD2<UInt32>] = []

    // The low seven bits match reclip.rs. A nonzero glyph count uses the
    // final optional slot, preserving all 32 bits of each public field.
    private enum Slot: Int { case hits, wheel, overlay, help, drop, pages, images, glyphs }
    var rangeMask: UInt8 { mask & 0x7f }
    var extraBytes: Int { extras.capacity * MemoryLayout<SIMD2<UInt32>>.stride }

    private subscript(slot: Slot) -> (UInt32, UInt32) {
        get {
            let bit: UInt8 = 1 << slot.rawValue
            guard mask & bit != 0 else { return (0, 0) }
            let value = extras[(mask & (bit - 1)).nonzeroBitCount]
            return (value.x, value.y)
        }
        set {
            let bit: UInt8 = 1 << slot.rawValue
            let index = (mask & (bit - 1)).nonzeroBitCount
            // A help or drop sequence can depend on a zero-length hit
            // range. Public setters also preserve explicit empty offsets.
            if newValue == (0, 0) && !(slot == .hits && mask & 0x18 != 0) {
                if mask & bit != 0 { extras.remove(at: index); mask &= ~bit }
            } else if mask & bit == 0 {
                extras.insert(SIMD2(newValue.0, newValue.1), at: index)
                mask |= bit
            } else {
                extras[index] = SIMD2(newValue.0, newValue.1)
            }
        }
    }

    public var hits: (UInt32, UInt32) {
        get { self[.hits] }
        set { self[.hits] = newValue }
    }
    public var wheel: (UInt32, UInt32) {
        get { self[.wheel] }
        set { self[.wheel] = newValue }
    }
    public var overlay: (UInt32, UInt32) {
        get { self[.overlay] }
        set { self[.overlay] = newValue }
    }
    public var help: (UInt32, UInt32) {
        get { self[.help] }
        set { self[.help] = newValue; self[.hits] = hits }
    }
    public var drop: (UInt32, UInt32) {
        get { self[.drop] }
        set { self[.drop] = newValue; self[.hits] = hits }
    }
    public var pages: (UInt32, UInt32) {
        get { self[.pages] }
        set { self[.pages] = newValue }
    }
    public var images: (UInt32, UInt32) {
        get { self[.images] }
        set { self[.images] = newValue }
    }
    public var glyphs: UInt32 {
        get { self[.glyphs].0 }
        set { self[.glyphs] = (newValue, 0) }
    }
    public var fits: Bool {
        get { flags & 1 != 0 }
        set { flags = (flags & ~1) | (newValue ? 1 : 0) }
    }

    public init(
        id: NodeId = NodeId(UInt64.max),
        epoch: UInt32 = 0,
        up: UInt32 = 0,
        own: UInt64 = 0,
        inh: UInt64 = 0,
        end: UInt32 = 0,
        inst: (UInt32, UInt32) = (0, 0),
        hits: (UInt32, UInt32) = (0, 0),
        wheel: (UInt32, UInt32) = (0, 0),
        overlay: (UInt32, UInt32) = (0, 0),
        help: (UInt32, UInt32) = (0, 0),
        drop: (UInt32, UInt32) = (0, 0),
        fits: Bool = false,
        keep: Bool = false
    ) {
        self.id = id
        self.epoch = epoch
        self.up = up
        self.own = own
        self.inh = inh
        self.end = end
        self.inst = inst
        self.keep = keep
        self.fits = fits
        self.hits = hits
        self.wheel = wheel
        self.overlay = overlay
        self.help = help
        self.drop = drop
    }

    public static func == (lhs: PaintRec, rhs: PaintRec) -> Bool {
        lhs.id == rhs.id && lhs.epoch == rhs.epoch && lhs.up == rhs.up && lhs.own == rhs.own
            && lhs.inh == rhs.inh && lhs.end == rhs.end && lhs.inst == rhs.inst
            && lhs.flags == rhs.flags && lhs.keep == rhs.keep && lhs.captureSlot == rhs.captureSlot
            && lhs.mask == rhs.mask && lhs.extras == rhs.extras
    }

    /// A recorded own hit is distinct from hits emitted by descendants.
    /// Older Swift callers infer it from the ranges until explicitly set.
    public var hasOwnHit: Bool {
        get {
            if flags & 4 != 0 { return flags & 2 != 0 }
            return hits.1 > hits.0 || wheel.1 > wheel.0 || help.1 > help.0 || drop.1 > drop.0
        }
        set { flags = (flags & ~2) | 4 | (newValue ? 2 : 0) }
    }

    /// Store a fresh scan's [hits, wheel, overlay, help, drop, pages, images].
    mutating func storeRanges(_ ranges: [(UInt32, UInt32)]) {
        precondition(ranges.count == 7)
        let count = glyphs
        mask = 0
        extras.removeAll(keepingCapacity: true)
        for (index, range) in ranges.enumerated() where range.1 > range.0 {
            mask |= 1 << index
        }
        if mask & 0x18 != 0 { mask |= 1 }
        extras.reserveCapacity(mask.nonzeroBitCount + (count == 0 ? 0 : 1))
        for (index, range) in ranges.enumerated() where mask & (1 << index) != 0 {
            extras.append(SIMD2(range.0, range.1))
        }
        glyphs = count
    }

    /// Rebase a copied subtree on its new node and output stream starts.
    func rebased(from root: Self, bases: [UInt32], old: UInt32, new: UInt32, up: UInt32, inherited: UInt64) -> Self {
        precondition(bases.count == 8)
        var result = self
        result.up = up
        result.inh = inherited
        result.end = end - old + new
        result.inst = (inst.0 - root.inst.0 + bases[0], inst.1 - root.inst.0 + bases[0])
        if captureSlot != 0 { result.captureSlot = .max }
        var remaining = rangeMask
        var index = 0
        while remaining != 0 {
            let slot = remaining.trailingZeroBitCount
            let start = root[Slot(rawValue: slot)!].0
            let range = extras[index]
            result.extras[index] = SIMD2(range.x - start + bases[slot + 1], range.y - start + bases[slot + 1])
            remaining &= remaining - 1
            index += 1
        }
        return result
    }

    /// Only the five hit channels are relative to a retained capture.
    /// Atlas pages and image placements stay in the original stream.
    mutating func rebaseRetainedHits(_ offsets: [UInt32], clampingEnds: Bool = false) {
        precondition(offsets.count == 5)
        var remaining = rangeMask & 0x1f
        var index = 0
        while remaining != 0 {
            let base = offsets[remaining.trailingZeroBitCount]
            let r = extras[index]
            if clampingEnds {
                extras[index].y = min(r.y, base)
            } else {
                extras[index] = SIMD2(max(r.x, base) - base, max(r.y, base) - base)
            }
            remaining &= remaining - 1
            index += 1
        }
    }
}

/// Per-node metadata recorded alongside `PaintRec` to decide and execute scroll-translated reuse.
public struct ShiftRec: Sendable, Equatable {
    public static let emptyBounds = SIMD4<Float>(.infinity, .infinity, -.infinity, -.infinity)

    /// The base excludes the origin, group rect, clips and fade origins.
    public var inhBase: UInt64
    public var flags: PaintShiftFlags
    public var containment: PaintContainShift
    var selfOriginRoot: Bool
    /// Inherited `[dx, dy, snap.rigid.x, snap.rigid.y]` entering this node.
    public var origin: SIMD4<Float>
    /// Conservative device-pixel bounds covering every node, shadow, outline, instance and text band.
    public var bounds: SIMD4<Float>
    /// Tighter device-pixel bounds of `screenR ± m` across this subtree.
    public var cull: SIMD4<Float>

    public init(
        inhBase: UInt64 = 0,
        origin: SIMD4<Float> = .zero,
        bounds: SIMD4<Float> = ShiftRec.emptyBounds,
        cull: SIMD4<Float> = ShiftRec.emptyBounds,
        flags: PaintShiftFlags = [],
        containment: PaintContainShift = []
    ) {
        self.containment = containment
        self.selfOriginRoot = containment.contains(.selfOrigin)
        self.inhBase = inhBase
        self.origin = origin
        self.bounds = bounds
        self.cull = cull
        self.flags = flags
    }
}

public enum ShiftMode: Sendable, Equatable {
    case offscreen
    case visible
}

/// Snapshot of inherited paint state entering a subtree for `PaintKeep.planShift`.
public struct ShiftInheritState: Sendable, Equatable {
    public var dx: Float
    public var dy: Float
    public var rigid: SIMD2<Float>
    public var snapPhasePx: Float
    public var clip: SIMD4<Float>
    public var paintClip: SIMD4<Float>
    public var groupRect: SIMD4<Float>
    public var paintFadeExtent: SIMD4<Float>
    public var paintFadeOrigin: SIMD4<Float>
    public var hitFadeExtent: SIMD4<Float>
    public var hitFadeOrigin: SIMD4<Float>
    public var roundedMask: (rect: SIMD4<Float>, radii: SIMD4<Float>)?
    public var scale: Float
    public var turn: Float
    public var inCache: Bool
    public var skipPaint: Bool
    public var anchorHidden: Bool
    public var snapLayer: UInt32
    public var snapSteady = SIMD2<Float>.zero
    public var snapContain = SIMD2<Float>.zero
    public var rigidGlidingX = false
    public var rigidCorrectionX: Float = 0
    public var outgoingRigidX: Float?
    var layerWitness: PixelSnap.LayerSnap?
    public var snapParentMoving: Bool
    public var hasStickyHold: Bool
    /// A sticky node or the child of a viewport with a sticky band.
    public var stickyBoundary = false
    public var groupHidden = false
    public var anchor = SIMD2<Float>.zero
    public var anchorTo = SIMD2<Float>.zero
    public var cover = SIMD2<Float>.zero
    public var pressOffBy = SIMD2<Float>.zero
    public var scrollDyError: Float = 0
    public var scrollRigidError: Float = 0
    public var snapPhaseError: Float = 0
    public var viewport: SIMD4<Float>

    public init(
        dx: Float = 0,
        dy: Float = 0,
        rigid: SIMD2<Float> = .zero,
        snapPhasePx: Float = 0,
        clip: SIMD4<Float> = SIMD4(0, 0, 1000, 1000),
        paintClip: SIMD4<Float> = SIMD4(0, 0, 1000, 1000),
        groupRect: SIMD4<Float> = .zero,
        paintFadeExtent: SIMD4<Float> = .zero,
        paintFadeOrigin: SIMD4<Float> = .zero,
        hitFadeExtent: SIMD4<Float> = .zero,
        hitFadeOrigin: SIMD4<Float> = .zero,
        roundedMask: (rect: SIMD4<Float>, radii: SIMD4<Float>)? = nil,
        scale: Float = 1,
        turn: Float = 0,
        inCache: Bool = false,
        skipPaint: Bool = false,
        anchorHidden: Bool = false,
        snapLayer: UInt32 = 0,
        snapParentMoving: Bool = false,
        hasStickyHold: Bool = false,
        viewport: SIMD4<Float> = SIMD4(0, 0, 1000, 1000)
    ) {
        self.dx = dx
        self.dy = dy
        self.rigid = rigid
        self.snapPhasePx = snapPhasePx
        self.clip = clip
        self.paintClip = paintClip
        self.groupRect = groupRect
        self.paintFadeExtent = paintFadeExtent
        self.paintFadeOrigin = paintFadeOrigin
        self.hitFadeExtent = hitFadeExtent
        self.hitFadeOrigin = hitFadeOrigin
        self.roundedMask = roundedMask
        self.scale = scale
        self.turn = turn
        self.inCache = inCache
        self.skipPaint = skipPaint
        self.anchorHidden = anchorHidden
        self.snapLayer = snapLayer
        self.snapParentMoving = snapParentMoving
        self.hasStickyHold = hasStickyHold
        self.viewport = viewport
    }

    public static func == (lhs: ShiftInheritState, rhs: ShiftInheritState) -> Bool {
        lhs.dx == rhs.dx && lhs.dy == rhs.dy && lhs.rigid == rhs.rigid
            && lhs.snapPhasePx == rhs.snapPhasePx && lhs.clip == rhs.clip
            && lhs.paintClip == rhs.paintClip && lhs.groupRect == rhs.groupRect
            && lhs.paintFadeExtent == rhs.paintFadeExtent && lhs.paintFadeOrigin == rhs.paintFadeOrigin
            && lhs.hitFadeExtent == rhs.hitFadeExtent && lhs.hitFadeOrigin == rhs.hitFadeOrigin
            && lhs.roundedMask?.rect == rhs.roundedMask?.rect && lhs.roundedMask?.radii == rhs.roundedMask?.radii
            && lhs.scale == rhs.scale && lhs.turn == rhs.turn && lhs.inCache == rhs.inCache
            && lhs.skipPaint == rhs.skipPaint && lhs.anchorHidden == rhs.anchorHidden
            && lhs.snapLayer == rhs.snapLayer && lhs.snapParentMoving == rhs.snapParentMoving
            && lhs.snapSteady == rhs.snapSteady && lhs.snapContain == rhs.snapContain
            && lhs.rigidGlidingX == rhs.rigidGlidingX && lhs.rigidCorrectionX == rhs.rigidCorrectionX
            && lhs.outgoingRigidX == rhs.outgoingRigidX && lhs.layerWitness == rhs.layerWitness
            && lhs.hasStickyHold == rhs.hasStickyHold && lhs.viewport == rhs.viewport
            && lhs.stickyBoundary == rhs.stickyBoundary && lhs.groupHidden == rhs.groupHidden
            && lhs.anchor == rhs.anchor && lhs.anchorTo == rhs.anchorTo
            && lhs.cover == rhs.cover && lhs.pressOffBy == rhs.pressOffBy
            && lhs.scrollDyError == rhs.scrollDyError && lhs.scrollRigidError == rhs.scrollRigidError
            && lhs.snapPhaseError == rhs.snapPhaseError
    }
}

/// Validated scroll-shift reuse plan (`paint/shift.rs::ShiftPlan`).
public struct ShiftPlan: Sendable, Equatable {
    public var mode: ShiftMode
    public var ddx: Float
    public var ddy: Float
    public var ddxPx: Float
    public var ddyPx: Float
    public var shiftX: Float
    public var shiftY: Float
    public var oldOuterClip: SIMD4<Float>
    public var oldOuterPaintClip: SIMD4<Float>
    public var clipChanged = false
    public var pixelScale: Float = 1
    public var containment: PaintContainShift = []
    public var containXShifted = false
    public var outerSnapSteadyX: Float = 0
    public var outerSnapContainX: Float = 0
    public var snapLayer: UInt32 = 0
    public var outerFadeOrigin = NO_CLIP
    public var outerPaintFadeOrigin = NO_CLIP
    public var fadeOriginChanged = false
    public var outerClip: SIMD4<Float>
    public var outerPaintClip: SIMD4<Float>
    public var outerGroupRect: SIMD4<Float>
    public var groupRectMoved: Bool
    public var inhBase: UInt64
    public var inhFull: UInt64
    public var flags: PaintShiftFlags

    public init(
        mode: ShiftMode,
        ddx: Float,
        ddy: Float,
        ddxPx: Float,
        ddyPx: Float,
        shiftX: Float,
        shiftY: Float,
        outerClip: SIMD4<Float>,
        outerPaintClip: SIMD4<Float>,
        outerGroupRect: SIMD4<Float>,
        groupRectMoved: Bool,
        inhBase: UInt64,
        inhFull: UInt64,
        flags: PaintShiftFlags
    ) {
        self.mode = mode
        self.ddx = ddx
        self.ddy = ddy
        self.ddxPx = ddxPx
        self.ddyPx = ddyPx
        self.shiftX = shiftX
        self.shiftY = shiftY
        self.oldOuterClip = outerClip
        self.oldOuterPaintClip = outerPaintClip
        self.outerClip = outerClip
        self.outerPaintClip = outerPaintClip
        self.outerGroupRect = outerGroupRect
        self.groupRectMoved = groupRectMoved
        self.inhBase = inhBase
        self.inhFull = inhFull
        self.flags = flags
    }
}

/// PaintKeep subtree shift planner, instance translator, and parent metadata folder
/// (`paint/keep.rs` & `paint/shift.rs`).
public struct PaintKeep: Sendable {
    public var recs: [PaintRec] = []
    public var prev: [PaintRec] = []
    public var shift: [ShiftRec] = []
    public var prevShift: [ShiftRec] = []
    public var kept: Int = 0
    public var modalKey: UInt64 = 0

    public init() {}

    @inline(__always)
    public static func unionBounds(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
        RuntimeRect.union(a, b)
    }

    @inline(__always)
    public static func intersectBounds(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
        RuntimeRect.intersect(a, b)
    }

    @inline(__always)
    public static func isPow2Scale(_ s: Float) -> Bool {
        s == 1.0 || s == 2.0 || s == 4.0
    }

    /// Combines `base`, `[dx, dy, rigid.x, rigid.y]` and `groupRect` into the inherited paint key
    /// (`shift.rs::inh_key_from_base`, commit `f3713f11d`).
    @inline(__always)
    public static func inhKeyFromBase(
        base: UInt64, origin: SIMD4<Float>, groupRect: SIMD4<Float>,
        clip: SIMD4<Float> = NO_CLIP, paintClip: SIMD4<Float> = NO_CLIP,
        fadeOrigin: SIMD4<Float> = NO_CLIP, paintFadeOrigin: SIMD4<Float> = NO_CLIP,
        containX: SIMD4<Float> = .zero
    ) -> UInt64 {
        // Match rune_motion::Fx. Two Float bit patterns are packed per word.
        var h: UInt64 = 0
        func word(_ value: UInt64) {
            h = ((h << 5 | h >> 59) ^ value) &* 0x517c_c1b7_2722_0a95
        }
        func bits(_ v: SIMD4<Float>) {
            word(UInt64(v.x.bitPattern) | UInt64(v.y.bitPattern) << 32)
            word(UInt64(v.z.bitPattern) | UInt64(v.w.bitPattern) << 32)
        }
        word(base)
        bits(origin)
        bits(containX)
        bits(groupRect)
        bits(clip)
        bits(paintClip)
        bits(fadeOrigin)
        bits(paintFadeOrigin)
        return h
    }

    /// Conservative device bounds for a shift, including primitive-specific damage.
    public static func reach(_ inst: RenderInstance) -> SIMD4<Float> {
        let kind = inst.params.y
        let pad: Float = (kind == KIND_SHADOW) ? (inst.params.z * 3.0 + 2.0) : 2.0
        let padded = RuntimeRect.inset(RuntimeRect.edges(xywh: inst.rect), by: SIMD4(repeating: -pad))
        guard let damage = inst.damageQuadBounds() else { return padded }
        return unionBounds(padded, damage)
    }

    /// Folds closed child `childIdx`'s shift metadata into its parent `parentIdx`
    /// (`shift.rs::fold_into_parent`, commit `b5aa2ce22`).
    public static func foldIntoParent(
        parentHasClip: Bool,
        recs: inout [PaintRec],
        shift: inout [ShiftRec],
        child childIdx: Int,
        parent parentIdx: Int
    ) {
        guard recs.indices.contains(childIdx), recs.indices.contains(parentIdx),
              shift.indices.contains(childIdx), shift.indices.contains(parentIdx) else { return }
        if recs[childIdx].rangeMask & 0x1f != 0 || recs[childIdx].hasOwnHit {
            shift[childIdx].flags.insert(.hasHit)
        }
        let child = shift[childIdx]
        recs[parentIdx].keep = recs[parentIdx].keep && recs[childIdx].keep
        shift[parentIdx].bounds = unionBounds(shift[parentIdx].bounds, child.bounds)
        shift[parentIdx].cull = unionBounds(shift[parentIdx].cull, child.cull)
        shift[parentIdx].containment.formUnion(child.containment)
        if shift[parentIdx].selfOriginRoot && child.containment.contains(.origin) {
            shift[parentIdx].containment.insert(.nestedMix)
        }
        // SELF_LAYER is local. Descendants contribute HAS_LAYER only.
        let propagated: PaintShiftFlags = [.anySeen, .innerClip, .innerHover, .clipHit, .hasHit,
                                            .hasLayer, .innerRound, .hasTextFade, .innerGroupHidden]
        shift[parentIdx].flags.formUnion(child.flags.intersection(propagated))
        if parentHasClip && child.flags.contains(.hasHit) {
            shift[parentIdx].flags.insert(.clipHit)
        }
        let retainMask = child.flags.union(PaintShiftFlags(rawValue: ~(PaintShiftFlags.shiftVis.rawValue | PaintShiftFlags.shiftOff.rawValue)))
        shift[parentIdx].flags.formIntersection(retainMask)
    }

    /// Decides whether clean subtree with record `rec` / `sr` can be reused by shifting its last
    /// paint by the rigid scroll delta in `inh` (`shift.rs::plan`, commits `f3713f11d` & `af40644a8`).
    public static func planShift(
        rec: PaintRec,
        sr: ShiftRec,
        oldGroupRect: SIMD4<Float>,
        inh: ShiftInheritState,
        inhBase: UInt64,
        inhFull: UInt64,
        pixelScale s: Float
    ) -> ShiftPlan? {
        var previous = inh
        previous.groupRect = oldGroupRect
        return planShift(rec: rec, sr: sr, previous: previous, inh: inh, inhBase: inhBase,
                         inhFull: inhFull, pixelScale: s)
    }

    /// Compare both parent states so clipping alone can reuse a safe subtree.
    public static func planShift(
        rec: PaintRec, sr: ShiftRec, previous: ShiftInheritState, inh: ShiftInheritState,
        inhBase: UInt64, inhFull: UInt64, pixelScale s: Float
    ) -> ShiftPlan? {
        guard sr.inhBase == inhBase, s > 0, s.isFinite,
              inh.scale == 1, inh.turn == 0, inh.anchor == inh.anchorTo,
              !inh.inCache, !inh.skipPaint, !inh.anchorHidden,
              !inh.snapParentMoving, !inh.hasStickyHold,
              inh.cover == .zero, inh.pressOffBy == .zero,
              inh.scrollDyError == 0, inh.scrollRigidError == 0, inh.snapPhaseError == 0 else { return nil }
        let clipAxes = PaintReclip.changedAxes(previous.clip, inh.clip, previous.paintClip, inh.paintClip)
        let fadeAxes = PaintReclip.changedAxes(previous.hitFadeOrigin, inh.hitFadeOrigin,
                                               previous.paintFadeOrigin, inh.paintFadeOrigin)
        let changedAxes = clipAxes | fadeAxes
        if changedAxes != 0 && inh.stickyBoundary { return nil }
        let ddx = inh.dx - sr.origin.x
        let ddy = inh.dy - sr.origin.y
        guard ddx.isFinite, ddy.isFinite,
              inh.rigid.x - sr.origin.z == ddx, inh.rigid.y - sr.origin.w == ddy else { return nil }
        let old = previous.groupRect
        let groupRectMoved = (0..<4).contains { inh.groupRect[$0].bitPattern != old[$0].bitPattern }
        if inh.groupHidden || sr.flags.contains(.innerGroupHidden) {
            guard inh.groupRect == old + SIMD4(ddx, ddy, ddx, ddy) else { return nil }
        }
        guard ddx != 0 || ddy != 0 || changedAxes != 0 || groupRectMoved else { return nil }

        guard Snap.grid(inh.dx, scale: s) == inh.dx,
              Snap.grid(inh.dy, scale: s) == inh.dy,
              Snap.grid(sr.origin.x, scale: s) == sr.origin.x,
              Snap.grid(sr.origin.y, scale: s) == sr.origin.y else {
            return nil
        }
        let maxMag: Float = isPow2Scale(s) ? 65536.0 : 8192.0
        guard abs(inh.dx) < maxMag, abs(inh.dy) < maxMag,
              abs(sr.origin.x) < maxMag, abs(sr.origin.y) < maxMag,
              abs(inh.rigid.x) < maxMag, abs(inh.rigid.y) < maxMag,
              abs(sr.origin.z) < maxMag, abs(sr.origin.w) < maxMag else {
            return nil
        }

        let ddxPx = ddx * s
        let ddyPx = ddy * s
        func snapped(_ value: Float) -> Float { floor(PixelSnap.quantizePx(value) + 0.5) }
        let shiftX = snapped(inh.rigid.x * s) - snapped(sr.origin.z * s)
        let shiftY = snapped(inh.rigid.y * s + inh.snapPhasePx) - snapped(sr.origin.w * s + inh.snapPhasePx)

        guard let shifted = sr.containment.verify(sr: sr, old: previous, current: inh, scale: s,
                                                  delta: SIMD2(ddx, ddy), pixels: SIMD2(ddxPx, ddyPx),
                                                  snapped: SIMD2(shiftX, shiftY)) else { return nil }
        if ddy != 0 && !((sr.cull.y > 0 && sr.cull.y + ddyPx > 0) || (sr.cull.w < 0 && sr.cull.w + ddyPx < 0)) {
            return nil
        }
        if ddx != 0 && !((sr.cull.x > 0 && sr.cull.x + ddxPx > 0) || (sr.cull.z < 0 && sr.cull.z + ddxPx < 0)) {
            return nil
        }

        let vp = inh.viewport
        let visClip = inh.paintClip
        let mode: ShiftMode
        if !sr.flags.contains(.anySeen) {
            guard sr.flags.contains(.shiftOff), !(fadeAxes != 0 && sr.flags.contains(.innerClip)),
                  rec.inst.0 == rec.inst.1, rec.rangeMask & 0x5f == 0, !rec.hasOwnHit else { return nil }
            if visClip.z > visClip.x && visClip.w > visClip.y {
                let round = sr.flags.contains(.innerRound)
                let v = round ? visClip : intersectBounds(visClip, vp)
                let r = round ? sr.bounds : sr.cull
                guard r.z + ddxPx < v.x - 3 || r.x + ddxPx > v.z + 3 ||
                      r.w + ddyPx < v.y - 3 || r.y + ddyPx > v.w + 3 else { return nil }
            }
            mode = .offscreen
        } else {
            guard sr.flags.contains(.shiftVis), !sr.flags.contains([.innerRound, .hasTextFade]) else { return nil }
            if changedAxes != 0 {
                let nested = !sr.flags.isDisjoint(with: [.innerClip, .hasLayer])
                if PaintReclip.blocked(old: previous, new: inh, nested: nested) { return nil }
                if clipAxes != 0 && !sr.flags.isDisjoint(with: [.hasLayer, .innerRound]) &&
                    (0..<4).contains(where: { abs(previous.paintClip[$0]) >= PaintReclip.open }) { return nil }
            }
            if sr.flags.contains(.innerClip) {
                // The inset below keeps both poses clear of stationary corner arcs.
                // A moving mask or a nested layer still needs a fresh clip walk.
                if inh.roundedMask != nil || previous.roundedMask != nil {
                    guard !sr.flags.contains(.hasLayer), clipAxes == 0,
                          previous.roundedMask?.rect == inh.roundedMask?.rect,
                          previous.roundedMask?.radii == inh.roundedMask?.radii else { return nil }
                }
                if sr.flags.contains(.clipHit) && (shiftX != ddxPx || shiftY != ddyPx) {
                    return nil
                }
            }
            var safe = intersectBounds(intersectBounds(inh.clip, visClip), vp)
            if clipAxes != 0 {
                safe = intersectBounds(safe, intersectBounds(previous.clip, previous.paintClip))
            }
            PaintReclip.inset(&safe, width: inh.paintFadeExtent, origin: inh.paintFadeOrigin)
            PaintReclip.inset(&safe, width: inh.hitFadeExtent, origin: inh.hitFadeOrigin)
            if fadeAxes != 0 {
                PaintReclip.inset(&safe, width: inh.paintFadeExtent, origin: previous.paintFadeOrigin)
                PaintReclip.inset(&safe, width: inh.hitFadeExtent, origin: previous.hitFadeOrigin)
            }
            if let (mask, radii) = inh.roundedMask {
                let e = SIMD4(cornerExtent(radii.x), cornerExtent(radii.y),
                              cornerExtent(radii.z), cornerExtent(radii.w))
                if ddx != 0 {
                    safe.x = max(safe.x, mask.x + max(e.x, e.w))
                    safe.z = min(safe.z, mask.z - max(e.y, e.z))
                }
                if ddy != 0 {
                    safe.y = max(safe.y, mask.y + max(e.x, e.y))
                    safe.w = min(safe.w, mask.w - max(e.z, e.w))
                }
            }
            // Both exact point motion and snapped instance motion must stay
            // three pixels inside every affected edge before and after the move.
            for axis in 0...1 {
                let delta = axis == 0 ? ddxPx : ddyPx
                let step = axis == 0 ? shiftX : shiftY
                if delta == 0 && changedAxes & (1 << axis) == 0 { continue }
                let lo = safe[axis] + 3
                let hi = safe[axis + 2] - 3
                guard sr.bounds[axis] >= lo, sr.bounds[axis + 2] <= hi,
                      sr.bounds[axis] + min(delta, step) >= lo,
                      sr.bounds[axis + 2] + max(delta, step) <= hi else { return nil }
            }
            mode = .visible
        }

        var plan = ShiftPlan(
            mode: mode,
            ddx: ddx,
            ddy: ddy,
            ddxPx: ddxPx,
            ddyPx: ddyPx,
            shiftX: shiftX,
            shiftY: shiftY,
            outerClip: inh.clip,
            outerPaintClip: visClip,
            outerGroupRect: inh.groupRect,
            groupRectMoved: groupRectMoved,
            inhBase: inhBase,
            inhFull: inhFull,
            flags: sr.flags
        )
        plan.containment = sr.containment
        plan.containXShifted = shifted
        plan.outerSnapSteadyX = inh.snapSteady.x
        plan.outerSnapContainX = inh.snapContain.x
        plan.snapLayer = inh.snapLayer
        plan.oldOuterClip = previous.clip
        plan.oldOuterPaintClip = previous.paintClip
        plan.clipChanged = clipAxes != 0
        plan.pixelScale = s
        plan.fadeOriginChanged = fadeAxes != 0
        plan.outerFadeOrigin = inh.hitFadeOrigin
        plan.outerPaintFadeOrigin = inh.paintFadeOrigin
        return plan
    }

    /// Use `shiftInstances` for a range containing isolated layers.
    public static func shiftInstance(_ q: inout RenderInstance, plan: ShiftPlan) {
        var depth = 0
        PaintReclip.translate(&q, by: SIMD2(plan.shiftX, plan.shiftY), outer: plan.outerPaintClip,
                              previous: plan.clipChanged ? plan.oldOuterPaintClip : nil,
                              inner: plan.flags.contains(.innerClip), depth: &depth)
    }

    /// Rebase this root and propagate its bounds and eligibility to the parent.
    public mutating func finishCopiedSubtree(
        nodeIdx: Int,
        parentIdx: Int?,
        parentHasClip: Bool,
        plan: ShiftPlan
    ) {
        guard shift.indices.contains(nodeIdx) else { return }
        for e in 0..<4 {
            let delta = e & 1 == 0 ? plan.ddx : plan.ddy
            shift[nodeIdx].origin[e] = Self.shiftOffset(shift[nodeIdx].origin[e], delta: delta,
                                                       scale: plan.pixelScale, pow2: Self.isPow2Scale(plan.pixelScale))
        }
        let pixels = SIMD4(plan.ddxPx, plan.ddyPx, plan.ddxPx, plan.ddyPx)
        shift[nodeIdx].bounds += pixels
        shift[nodeIdx].cull += pixels
        shift[nodeIdx].inhBase = plan.inhBase
        if recs.indices.contains(nodeIdx) { recs[nodeIdx].inh = plan.inhFull }

        if let p = parentIdx {
            Self.foldIntoParent(
                parentHasClip: parentHasClip,
                recs: &recs,
                shift: &shift,
                child: nodeIdx,
                parent: p
            )
        }
        kept += 1
    }

    /// Computes a shared modal-scope key that changes whenever the active modal changes,
    /// preventing stale `PaintKeep` reuse across modal open/close transitions (`keep_modal_tests.rs`).
    public static func computeModalScopeKey(activeModalPath: String?, memberCount: Int) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        if let path = activeModalPath {
            for b in path.utf8 {
                h ^= UInt64(b)
                h &*= 0x100_0000_01B3
            }
            h ^= UInt64(memberCount)
            h &*= 0x100_0000_01B3
        }
        return h
    }

    /// Rest-time scratch capacity shrinking helpers (`0657fdad8`: `shrink_vec`, `shrink_clear`,
    /// `shrink_map`, `shrink_set`).
    public static func shrinkArray<T>(_ array: inout [T], maxCapacity: Int = 256) {
        if array.capacity > max(maxCapacity, array.count * 2) {
            // reserveCapacity only grows. Rebuild the buffer to release its high-water storage.
            array = array.map { $0 }
        }
    }

    public static func shrinkClear<T>(_ array: inout [T], maxCapacity: Int = 256) {
        array.removeAll(keepingCapacity: array.capacity <= maxCapacity)
    }

    public static func shrinkDict<K: Hashable, V>(_ dict: inout [K: V], maxCapacity: Int = 128) {
        guard dict.capacity > max(maxCapacity, dict.count * 2) else { return }
        var compact = Dictionary<K, V>(minimumCapacity: dict.count)
        for (key, value) in dict { compact.updateValue(value, forKey: key) }
        dict = compact
    }

    public static func shrinkSet<T: Hashable>(_ set: inout Set<T>, maxCapacity: Int = 128) {
        guard set.capacity > max(maxCapacity, set.count * 2) else { return }
        var compact = Set<T>(minimumCapacity: set.count)
        for key in set { compact.insert(key) }
        set = compact
    }

    // MARK: - Folded layers (`keep_scan.rs::unmark_after`, upstream `7ce33b941`)

    /// A layer opened by node `owner` at instance `start` folded into its one primitive and took
    /// its marker out: what its subtree recorded after the marker moves down one. Only nodes
    /// recorded after `owner` this paint can have, all below `hi`.
    ///
    /// Any descendant whose recorded range contains that folded primitive now points at an
    /// instance mutated by `owner`'s clip, fade or opacity, so it cannot be copied independently of
    /// `owner` on a later paint (including scroll-shifted reuse when `owner` itself cannot shift).
    public static func unmarkAfter(recs: inout [PaintRec], owner: Int, start: Int, hi: Int) {
        let upper = min(max(hi, owner + 1), recs.count)
        guard owner + 1 < upper else { return }
        let s = UInt32(clamping: start)
        for i in (owner + 1)..<upper {
            if recs[i].inst.0 > s { recs[i].inst.0 -= 1 }
            if recs[i].inst.1 > s { recs[i].inst.1 -= 1 }
            if recs[i].inst.0 <= s && s < recs[i].inst.1 {
                recs[i].keep = false
            }
        }
    }

    /// `unmarkAfter` on this keep's records.
    public mutating func unmarkAfter(owner: Int, start: Int, hi: Int) {
        Self.unmarkAfter(recs: &recs, owner: owner, start: start, hi: hi)
    }

    // MARK: - Own key (`keep_scan.rs::own_key_with`, upstream `c14bb8807`)

    /// The per-node rows, dissolve flags and modal membership paint reads besides the node
    /// (`own_key_with`). `additiveParent` is the parent's dissolve flag: a child of a dissolving
    /// parent paints additively, so toggling the parent's dissolve must repaint a kept child.
    public static func ownKey(
        rowDy: Float,
        rowH: Float,
        rowMask: Float,
        hasDissolve: Bool,
        dissolve: Bool,
        parentDissolve: Bool,
        hasModal: Bool,
        modalMember: Bool
    ) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        @inline(__always)
        func mix(_ v: UInt64) {
            h ^= v
            h &*= 0x100_0000_01B3
        }
        for v in [rowDy, rowH, rowMask] { mix(UInt64(v.bitPattern)) }
        let d = hasDissolve && dissolve
        let additive = hasDissolve && parentDissolve
        let modal = !hasModal || modalMember
        mix(UInt64((d ? 1 : 0) | ((modal ? 1 : 0) << 1) | ((additive ? 1 : 0) << 2)))
        return h
    }

    // MARK: - Scroll-shifted drawn rects (`shift.rs::shift_offset` / `shift_drawn`, upstream `187ba3760`)

    /// Shifts an inherited offset `old` (points) by `delta`, keeping a value on the 1/64 px grid on
    /// it at non-power-of-two scales (`shift_offset`).
    @inline(__always)
    public static func shiftOffset(_ old: Float, delta: Float, scale s: Float, pow2: Bool) -> Float {
        if delta == 0 { return old }
        if !pow2 && Snap.grid(old, scale: s) == old {
            return Snap.grid(old + delta, scale: s)
        }
        return old + delta
    }

    /// A copied node's drawn rect `[x, y, w, h]` (points) after a scroll shift (`shift_drawn`).
    ///
    /// `snapOff` is `El.pixelSnap(false)` on the node or above: fresh paint keeps its exact,
    /// unsnapped bounds, so its shifted rect comes from its exact scene rect plus its shifted
    /// inherited offsets (`dx`, `dy`, and a growth row's height when `rowH >= 0`) instead of
    /// rounding onto the 1/64 px grid.
    public static func shiftDrawn(
        _ old: SIMD4<Float>,
        plan: ShiftPlan,
        scale s: Float,
        pow2: Bool,
        snapOff: Bool,
        shiftedDx: Float,
        shiftedDy: Float,
        unsnapped: (exact: MotionRect, rowH: Float)?
    ) -> SIMD4<Float> {
        if snapOff {
            if let (exact, rowH) = unsnapped {
                var raw = SIMD4<Float>(exact.left + shiftedDx, exact.top + shiftedDy, exact.right + shiftedDx, exact.bottom + shiftedDy)
                if rowH >= 0 { raw.w = raw.y + rowH }
                let r = raw * s
                let screen = SIMD4<Float>(r.x, r.y, max(r.z, r.x), max(r.w, r.y))
                return SIMD4<Float>(screen.x / s, screen.y / s, (screen.z - screen.x) / s, (screen.w - screen.y) / s)
            }
            let nx = plan.ddx == 0 ? old.x : old.x + plan.ddx
            let ny = plan.ddy == 0 ? old.y : old.y + plan.ddy
            return SIMD4<Float>(nx, ny, old.z, old.w)
        }
        let nx = plan.ddx == 0 ? old.x : (pow2 ? old.x + plan.ddx : Snap.grid(old.x + plan.ddx, scale: s))
        let ny = plan.ddy == 0 ? old.y : (pow2 ? old.y + plan.ddy : Snap.grid(old.y + plan.ddy, scale: s))
        return SIMD4<Float>(nx, ny, old.z, old.w)
    }

    /// Whether a fresh drawn rect `a` matches the shifted copy `b` (`check_shifted`'s drawn-rect
    /// comparison): unsnapped rects on the grid and power-of-two scales compare exactly.
    public static func drawnMatches(_ a: SIMD4<Float>, _ b: SIMD4<Float>, snapOff: Bool,
                                    onGrid: Bool, pow2: Bool, original: SIMD4<Float>? = nil) -> Bool {
        if (snapOff && onGrid) || (!snapOff && pow2) { return a == b }
        let old = original ?? b
        let rx = max(abs(a.x + a.z), abs(b.x + b.z), abs(old.x) + abs(old.z))
        let ry = max(abs(a.y + a.w), abs(b.y + b.w), abs(old.y) + abs(old.w))
        if snapOff {
            return PaintReclip.near(a, b, reference: SIMD4(old.x, old.y, rx, ry), pow2: false)
        }
        return a.x == b.x && a.y == b.y && PaintReclip.near(a.z, b.z, reference: rx)
            && PaintReclip.near(a.w, b.w, reference: ry)
    }

    /// A node's text layout from text epoch `nodeTextEpoch` was shaped before the current
    /// `TextSystem` epoch (`drop_shaped`: async CJK fallback arrival, a font family switch,
    /// runtime font registration or a language change): it must lay out again, and a kept
    /// paint of it must not be copied (`Measurement::relayout` / `paint_keep`).
    @inline(__always)
    public static func textEpochStale(nodeTextEpoch: UInt64, current: UInt64, hasText: Bool) -> Bool {
        hasText && nodeTextEpoch != current
    }

    /// Bumps `rec`'s paint epoch to `next` when its text epoch went stale, so `PaintKeep`
    /// repaints it rather than copying stale `.notdef` quads. True when it bumped.
    @discardableResult
    public static func invalidateStaleText(_ rec: inout PaintRec, nodeTextEpoch: UInt64, current: UInt64, hasText: Bool, next: UInt32) -> Bool {
        guard textEpochStale(nodeTextEpoch: nodeTextEpoch, current: current, hasText: hasText) else { return false }
        rec.epoch = next
        rec.keep = false
        return true
    }
}

// MARK: - Runtime copy and verification controls

extension Runtime {
    /// Debug builds normally repaint retained commands and compare the result.
    /// Enable direct copying to exercise the release path in a headless test.
    /// This setting survives cache eviction. Release builds always copy.
    public func setPaintKeepCopies(_ copies: Bool) {
        #if DEBUG
        paintKeepCopies = copies
        #endif
    }

    /// Fail immediately on a retained paint mismatch in a debug build.
    public func setPaintKeepStrict(_ strict: Bool) {
        #if DEBUG
        paintKeepStrict = strict
        #endif
    }

    @inline(__always)
    internal var verifyPaintKeep: Bool {
        #if DEBUG
        !paintKeepCopies
        #else
        false
        #endif
    }
}

/// Retain only the shape commands. Hit geometry, masks, layers and scrolling
/// still use the current frame. The key covers all inputs to vector emission.
internal struct RetainedShapePaint {
    struct Key: Equatable {
        let rect: MotionRect
        let devRect: SIMD4<Float>
        let clip: SIMD4<Float>
        let exact: SIMD4<Float>
        let origin: SIMD2<Float>
        let rigid: SIMD2<Float>
        let pixelScale: Float
        let scale: Vec2
        let nonScalingStrokes: Bool
        let alpha: Float
        let snap: Bool
        let still: Bool
        let draw: Float
        let trim: Vec2?
        let press: Color?
        let pressFraction: Float
        let srgb: Bool
        let shapes: [Shape]
    }
    let key: Key
    let commands: [Primitive]
}

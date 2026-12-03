import Foundation
import RuneMotion

// =============================================================================
// PaintKeep & Scroll-Shift Subtree Reuse (`paint/keep.rs`, `paint/shift.rs`)
// Commits `b5aa2ce22`, `f3713f11d`, `af40644a8`, `0657fdad8`
// =============================================================================

/// Bitflags carried on `ShiftRec` to decide and execute scroll-translated subtree reuse.
public struct PaintShiftFlags: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let anySeen    = PaintShiftFlags(rawValue: 1 << 0)
    public static let shiftVis   = PaintShiftFlags(rawValue: 1 << 1)
    public static let shiftOff   = PaintShiftFlags(rawValue: 1 << 2)
    public static let innerClip  = PaintShiftFlags(rawValue: 1 << 3)
    public static let innerHover = PaintShiftFlags(rawValue: 1 << 4)
    public static let clipHit    = PaintShiftFlags(rawValue: 1 << 5)
    public static let hasHit     = PaintShiftFlags(rawValue: 1 << 6)
}

/// Per-node record stored in `PaintKeep` for subtree reuse and hit/instance range tracking.
public struct PaintRec: Sendable, Equatable {
    public var id: NodeId
    public var epoch: UInt32
    public var up: UInt32
    public var own: UInt64
    public var inh: UInt64
    public var end: UInt32
    public var inst: (UInt32, UInt32)
    public var hits: (UInt32, UInt32)
    public var wheel: (UInt32, UInt32)
    public var overlay: (UInt32, UInt32)
    public var help: (UInt32, UInt32)
    public var drop: (UInt32, UInt32)
    public var fits: Bool
    public var keep: Bool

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
        self.hits = hits
        self.wheel = wheel
        self.overlay = overlay
        self.help = help
        self.drop = drop
        self.fits = fits
        self.keep = keep
    }

    public static func == (lhs: PaintRec, rhs: PaintRec) -> Bool {
        lhs.id == rhs.id && lhs.epoch == rhs.epoch && lhs.up == rhs.up && lhs.own == rhs.own
            && lhs.inh == rhs.inh && lhs.end == rhs.end && lhs.inst == rhs.inst
            && lhs.hits == rhs.hits && lhs.wheel == rhs.wheel && lhs.overlay == rhs.overlay
            && lhs.help == rhs.help && lhs.drop == rhs.drop && lhs.fits == rhs.fits && lhs.keep == rhs.keep
    }

    public var hasOwnHit: Bool {
        hits.1 > hits.0 || wheel.1 > wheel.0 || help.1 > help.0 || drop.1 > drop.0
    }
}

/// Per-node metadata recorded alongside `PaintRec` to decide and execute scroll-translated reuse.
public struct ShiftRec: Sendable, Equatable {
    public static let emptyBounds = SIMD4<Float>(.infinity, .infinity, -.infinity, -.infinity)

    /// Hash of inherited paint state without `dx`, `dy`, `snap.rigid`, and `groupRect`.
    public var inhBase: UInt64
    /// Inherited `[dx, dy, snap.rigid.x, snap.rigid.y]` entering this node.
    public var origin: SIMD4<Float>
    /// Conservative device-pixel bounds covering every node, shadow, outline, instance and text band.
    public var bounds: SIMD4<Float>
    /// Tighter device-pixel bounds of `screenR ± m` across this subtree.
    public var cull: SIMD4<Float>
    public var flags: PaintShiftFlags

    public init(
        inhBase: UInt64 = 0,
        origin: SIMD4<Float> = .zero,
        bounds: SIMD4<Float> = ShiftRec.emptyBounds,
        cull: SIMD4<Float> = ShiftRec.emptyBounds,
        flags: PaintShiftFlags = []
    ) {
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
    public var snapParentMoving: Bool
    public var hasStickyHold: Bool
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
            && lhs.hasStickyHold == rhs.hasStickyHold && lhs.viewport == rhs.viewport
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
        SIMD4<Float>(min(a.x, b.x), min(a.y, b.y), max(a.z, b.z), max(a.w, b.w))
    }

    @inline(__always)
    public static func intersectBounds(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4<Float>(max(a.x, b.x), max(a.y, b.y), min(a.z, b.z), min(a.w, b.w))
    }

    @inline(__always)
    public static func isPow2Scale(_ s: Float) -> Bool {
        s == 1.0 || s == 2.0 || s == 4.0
    }

    /// Combines `base`, `[dx, dy, rigid.x, rigid.y]` and `groupRect` into the inherited paint key
    /// (`shift.rs::inh_key_from_base`, commit `f3713f11d`).
    @inline(__always)
    public static func inhKeyFromBase(base: UInt64, origin: SIMD4<Float>, groupRect: SIMD4<Float>) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325 ^ base
        @inline(__always)
        func mix(_ v: Float) {
            let bits = v == 0 ? UInt32(0) : v.bitPattern
            h ^= UInt64(bits)
            h &*= 0x100_0000_01B3
        }
        mix(origin.x); mix(origin.y); mix(origin.z); mix(origin.w)
        mix(groupRect.x); mix(groupRect.y); mix(groupRect.z); mix(groupRect.w)
        return h
    }

    /// Conservative device-pixel reach of `inst` including shadow blur, stroke/softness bleed,
    /// and turned glyph corners (`shift.rs::reach`).
    public static func reach(_ inst: RenderInstance) -> SIMD4<Float> {
        let kind = inst.params.y
        let pad: Float = (kind == KIND_SHADOW) ? (inst.params.z * 3.0 + 2.0) : 2.0
        var out = SIMD4<Float>(
            inst.rect.x - pad,
            inst.rect.y - pad,
            inst.rect.x + inst.rect.z + pad,
            inst.rect.y + inst.rect.w + pad
        )
        // Turned glyphs (KIND_GLYPH with params.x != 0) sweep up to their diagonal radius.
        if kind == KIND_GLYPH && abs(inst.params.x) > 1e-6 {
            let cx = inst.rect.x + inst.rect.z * 0.5
            let cy = inst.rect.y + inst.rect.w * 0.5
            let r = hypot(inst.rect.z * 0.5, inst.rect.w * 0.5) + 2.0
            out = unionBounds(out, SIMD4<Float>(cx - r, cy - r, cx + r, cy + r))
        }
        // Soft-edged rectangles or effect bleed (`params.z`).
        if (kind == KIND_EFFECT || kind == KIND_BACKDROP_BLUR) && inst.params.z > 0 {
            let b = inst.params.z + 2.0
            out = unionBounds(out, SIMD4<Float>(inst.rect.x - b, inst.rect.y - b, inst.rect.x + inst.rect.z + b, inst.rect.y + inst.rect.w + b))
        }
        return out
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
        if recs[childIdx].hasOwnHit {
            shift[childIdx].flags.insert(.hasHit)
        }
        let child = shift[childIdx]
        recs[parentIdx].keep = recs[parentIdx].keep && recs[childIdx].keep
        shift[parentIdx].bounds = unionBounds(shift[parentIdx].bounds, child.bounds)
        shift[parentIdx].cull = unionBounds(shift[parentIdx].cull, child.cull)
        let propagated: PaintShiftFlags = [.anySeen, .innerClip, .innerHover, .clipHit, .hasHit]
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
        guard sr.inhBase == inhBase, rec.overlay.0 == rec.overlay.1 else { return nil }
        guard inh.scale == 1.0,
              inh.turn == 0.0,
              !inh.inCache,
              !inh.skipPaint,
              !inh.anchorHidden,
              inh.snapLayer == 0,
              !inh.snapParentMoving,
              !inh.hasStickyHold else {
            return nil
        }
        let ddx = inh.dx - sr.origin.x
        let ddy = inh.dy - sr.origin.y
        guard (ddx != 0 || ddy != 0), ddx.isFinite, ddy.isFinite else { return nil }
        guard (inh.rigid.x - sr.origin.z) == ddx, (inh.rigid.y - sr.origin.w) == ddy else { return nil }

        let groupRectMoved: Bool
        if inh.groupRect == oldGroupRect {
            groupRectMoved = false
        } else if inh.groupRect == SIMD4<Float>(oldGroupRect.x + ddx, oldGroupRect.y + ddy, oldGroupRect.z + ddx, oldGroupRect.w + ddy) {
            groupRectMoved = true
        } else {
            return nil
        }

        // Scroll offsets sit on the 1/64 px grid; continuous spring shifts paint fresh.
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
        let shiftX = floor(inh.rigid.x * s + 0.5) - floor(sr.origin.z * s + 0.5)
        let shiftY = floor(inh.rigid.y * s + inh.snapPhasePx + 0.5) - floor(sr.origin.w * s + inh.snapPhasePx + 0.5)

        // Avoid crossing 0 on a moving axis so half-quantum rounding cannot flip sign.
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
            guard sr.flags.contains(.shiftOff),
                  rec.inst.0 == rec.inst.1,
                  !rec.hasOwnHit else {
                return nil
            }
            if visClip.z > visClip.x && visClip.w > visClip.y {
                let v = intersectBounds(visClip, vp)
                let pad: Float = 3.0
                let nx0 = sr.cull.x + ddxPx
                let ny0 = sr.cull.y + ddyPx
                let nx1 = sr.cull.z + ddxPx
                let ny1 = sr.cull.w + ddyPx
                let stillOff = nx1 < v.x - pad || nx0 > v.z + pad || ny1 < v.y - pad || ny0 > v.w + pad
                guard stillOff else { return nil }
            }
            mode = .offscreen
        } else {
            guard sr.flags.contains(.shiftVis) else { return nil }
            if sr.flags.contains(.innerClip) {
                // Inherited soft-edge fades stay safe when `safe` keeps the subtree clear of them;
                // only inherited rounded clip masks couple radii to inner clips (`f3713f11d`).
                if inh.roundedMask != nil { return nil }
                if sr.flags.contains(.clipHit) && (shiftX != ddxPx || shiftY != ddyPx) {
                    return nil
                }
            }
            var safe = intersectBounds(intersectBounds(inh.clip, visClip), vp)
            for (ext, orig) in [(inh.paintFadeExtent, inh.paintFadeOrigin), (inh.hitFadeExtent, inh.hitFadeOrigin)] {
                if ext.x > 0 { safe.x = max(safe.x, orig.x + ext.x) }
                if ext.y > 0 { safe.y = max(safe.y, orig.y + ext.y) }
                if ext.z > 0 { safe.z = min(safe.z, orig.z - ext.z) }
                if ext.w > 0 { safe.w = min(safe.w, orig.w - ext.w) }
            }
            if let (mask, radii) = inh.roundedMask {
                if ddx != 0 {
                    safe.x = max(safe.x, mask.x + max(radii.x, radii.w))
                    safe.z = min(safe.z, mask.z - max(radii.y, radii.z))
                }
                if ddy != 0 {
                    safe.y = max(safe.y, mask.y + max(radii.x, radii.y))
                    safe.w = min(safe.w, mask.w - max(radii.z, radii.w))
                }
            }
            let pad: Float = 3.0
            if ddy != 0 {
                let lo = safe.y + pad
                let hi = safe.w - pad
                if sr.bounds.y < lo || sr.bounds.w > hi
                    || sr.bounds.y + min(ddyPx, shiftY) < lo
                    || sr.bounds.w + max(ddyPx, shiftY) > hi {
                    return nil
                }
            }
            if ddx != 0 {
                let lo = safe.x + pad
                let hi = safe.z - pad
                if sr.bounds.x < lo || sr.bounds.z > hi
                    || sr.bounds.x + min(ddxPx, shiftX) < lo
                    || sr.bounds.z + max(ddxPx, shiftX) > hi {
                    return nil
                }
            }
            mode = .visible
        }

        return ShiftPlan(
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
    }

    /// Shifts a single `RenderInstance` according to `plan`, moving its geometry and inner clips
    /// while leaving the outer clip intact (`shift.rs::shift_instance`).
    @inline(__always)
    public static func shiftInstance(_ q: inout RenderInstance, plan: ShiftPlan) {
        q.rect.x += plan.shiftX
        q.rect.y += plan.shiftY
        let kind = q.params.y
        if kind == KIND_SEGMENT {
            // Segment stores endpoints in `radii = (ax, ay, bx, by)`.
            q.radii.x += plan.shiftX
            q.radii.y += plan.shiftY
            q.radii.z += plan.shiftX
            q.radii.w += plan.shiftY
        } else if kind == KIND_TRIANGLE {
            // Triangle stores `(v0.x, v0.y, v1.x, v1.y)` in `radii` and `(v2.x, v2.y, 0, 0)` in `uv`.
            q.radii.x += plan.shiftX
            q.radii.y += plan.shiftY
            q.radii.z += plan.shiftX
            q.radii.w += plan.shiftY
            q.uv.x += plan.shiftX
            q.uv.y += plan.shiftY
        } else if kind == KIND_IMAGE && q.params.z != 0 {
            // Wrapped/tiled image placement rect stored in `border`.
            q.border.x += plan.shiftX
            q.border.y += plan.shiftY
            q.border.z += plan.shiftX
            q.border.w += plan.shiftY
        }
        if plan.flags.contains(.innerClip) {
            if plan.shiftX != 0 {
                if q.clip.x != plan.outerPaintClip.x { q.clip.x += plan.shiftX }
                if q.clip.z != plan.outerPaintClip.z { q.clip.z += plan.shiftX }
            }
            if plan.shiftY != 0 {
                if q.clip.y != plan.outerPaintClip.y { q.clip.y += plan.shiftY }
                if q.clip.w != plan.outerPaintClip.w { q.clip.w += plan.shiftY }
            }
        }
    }

    /// Updates a copied subtree's shifted `ShiftRec` and folds it into its parent (`b5aa2ce22`).
    public mutating func finishCopiedSubtree(
        nodeIdx: Int,
        parentIdx: Int?,
        parentHasClip: Bool,
        plan: ShiftPlan
    ) {
        guard shift.indices.contains(nodeIdx) else { return }
        shift[nodeIdx].origin.x += plan.ddx
        shift[nodeIdx].origin.y += plan.ddy
        shift[nodeIdx].origin.z += plan.ddx
        shift[nodeIdx].origin.w += plan.ddy
        shift[nodeIdx].bounds.x += plan.shiftX
        shift[nodeIdx].bounds.y += plan.shiftY
        shift[nodeIdx].bounds.z += plan.shiftX
        shift[nodeIdx].bounds.w += plan.shiftY
        shift[nodeIdx].cull.x += plan.ddxPx
        shift[nodeIdx].cull.y += plan.ddyPx
        shift[nodeIdx].cull.z += plan.ddxPx
        shift[nodeIdx].cull.w += plan.ddyPx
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
            array.reserveCapacity(max(maxCapacity, array.count))
        }
    }

    public static func shrinkClear<T>(_ array: inout [T], maxCapacity: Int = 256) {
        array.removeAll(keepingCapacity: array.capacity <= maxCapacity)
    }

    public static func shrinkDict<K: Hashable, V>(_ dict: inout [K: V], maxCapacity: Int = 128) {
        if dict.isEmpty && dict.capacity > maxCapacity {
            dict = [:]
        }
    }

    public static func shrinkSet<T: Hashable>(_ set: inout Set<T>, maxCapacity: Int = 128) {
        if set.isEmpty && set.capacity > maxCapacity {
            set = []
        }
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
    public static func drawnMatches(_ a: SIMD4<Float>, _ b: SIMD4<Float>, snapOff: Bool, onGrid: Bool, pow2: Bool) -> Bool {
        if snapOff {
            return onGrid ? a == b : !(0..<4).contains { abs(a[$0] - b[$0]) > 1e-4 }
        }
        if pow2 { return a == b }
        return a.x == b.x && a.y == b.y && abs(a.z - b.z) <= 1e-4 && abs(a.w - b.w) <= 1e-4
    }

    // MARK: - Text epochs (`types.rs::Node::text_epoch`, upstream `36b387414`)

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

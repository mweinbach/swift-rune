// crates/rune/src/runtime/paint/reclip.rs
import RuneMotion

/// Edges inherited by the whole subtree use exact bit identity, including
/// signed zero. A finite nested edge moves with the content. NO_CLIP never moves.
enum PaintReclip {
    static let open: Float = 1e6

    static func changedAxes(_ old: SIMD4<Float>, _ new: SIMD4<Float>,
                            _ oldPaint: SIMD4<Float>, _ newPaint: SIMD4<Float>) -> UInt8 {
        var axes: UInt8 = 0
        for e in 0..<4 where old[e].bitPattern != new[e].bitPattern ||
            oldPaint[e].bitPattern != newPaint[e].bitPattern {
            axes |= 1 << (e & 1)
        }
        return axes
    }

    static func inset(_ safe: inout SIMD4<Float>, width: SIMD4<Float>, origin: SIMD4<Float>) {
        for e in 0..<4 where width[e] != 0 {
            let w = fadeMagnitude(width[e])
            safe[e] = e < 2 ? max(safe[e], origin[e] + w) : min(safe[e], origin[e] - w)
        }
    }

    static func near(_ a: Float, _ b: Float, reference: Float) -> Bool {
        guard a.isFinite, b.isFinite else { return false }
        let magnitude = max(abs(a), abs(b), reference.isFinite ? abs(reference) : 0)
        return abs(a - b) <= max(0.0001, 4 * magnitude.ulp)
    }

    static func near(_ a: SIMD4<Float>, _ b: SIMD4<Float>, reference: SIMD4<Float>, pow2: Bool) -> Bool {
        for e in 0..<4 {
            if pow2 {
                if !a[e].isFinite || a[e] != b[e] { return false }
            } else if !near(a[e], b[e], reference: reference[e]) { return false }
        }
        return true
    }

    /// Inside an isolated layer the paint clip starts at NO_CLIP. Its
    /// closed edges always move, even when one equals an outer edge.
    static func patch(_ clip: inout SIMD4<Float>, outer: SIMD4<Float>?,
                      previous: SIMD4<Float>?, inner: Bool, shift: SIMD2<Float>) {
        for e in 0..<4 {
            let delta = shift[e & 1]
            if let outer, let previous, clip[e].bitPattern == previous[e].bitPattern {
                clip[e] = outer[e]
            } else if inner, delta != 0, abs(clip[e]) < open, previous != nil || outer?[e] != clip[e] {
                clip[e] += delta
            }
        }
    }

    /// A moved fade edge may be re-clipped with its declaring viewport.
    /// An inherited fade from a different edge, or any intervening mask,
    /// requires fresh composition on the affected axis.
    static func blocked(old: ShiftInheritState, new: ShiftInheritState, nested: Bool) -> Bool {
        if new.roundedMask != nil { return true }
        for e in 0..<4 {
            let originMoved = old.hitFadeOrigin[e].bitPattern != new.hitFadeOrigin[e].bitPattern ||
                old.paintFadeOrigin[e].bitPattern != new.paintFadeOrigin[e].bitPattern
            if !originMoved && old.clip[e].bitPattern == new.clip[e].bitPattern &&
                old.paintClip[e].bitPattern == new.paintClip[e].bitPattern { continue }
            if nested {
                if originMoved || new.hitFadeExtent[e] != 0 || new.paintFadeExtent[e] != 0 { return true }
                continue
            }
            if new.hitFadeExtent[e] != 0 && (!old.clip[e].isFinite || !new.clip[e].isFinite ||
                old.clip[e] != old.hitFadeOrigin[e] || new.clip[e] != new.hitFadeOrigin[e]) { return true }
            if new.paintFadeExtent[e] != 0 && (!old.paintClip[e].isFinite || !new.paintClip[e].isFinite ||
                old.paintClip[e] != old.paintFadeOrigin[e] || new.paintClip[e] != new.paintFadeOrigin[e]) { return true }
        }
        return false
    }

    static func canTranslateLayer(_ q: RenderInstance) -> Bool {
        q.params.z == 0 && q.params.w == 0 && q.border.y == 0 && q.radii == .zero
    }

    /// Both scroll slots and retained paint translate geometry with the
    /// renderer's primitive-specific placement rules, including glyph pivots.
    static func translate(_ draw: inout RenderInstance, by shift: SIMD2<Float>,
                          outer: SIMD4<Float>, previous: SIMD4<Float>? = nil,
                          inner: Bool = true, depth: inout Int) {
        let kind = draw.params.y
        if kind == KIND_LAYER_END {
            depth = max(depth - 1, 0)
            return
        }
        if shift != .zero { draw.translateGeometry(dx: shift.x, dy: shift.y) }
        if depth > 0 {
            patch(&draw.clip, outer: nil, previous: nil, inner: true, shift: shift)
        } else if previous != nil || inner {
            patch(&draw.clip, outer: outer, previous: previous, inner: inner, shift: shift)
        }
        if kind == KIND_LAYER { depth += 1 }
    }
}

extension ShiftPlan {
    /// The visible descendant inherits its hit clip from the parent, even
    /// where the paint clip resets on entry to a new compositing layer.
    public func patchClips(_ state: inout ShiftInheritState, hasClip: Bool, inLayer: Bool) {
        let shift = SIMD2(shiftX, shiftY)
        PaintReclip.patch(&state.clip, outer: outerClip, previous: clipChanged ? oldOuterClip : nil,
                          inner: !clipChanged || hasClip, shift: shift)
        PaintReclip.patch(&state.paintClip, outer: inLayer ? nil : outerPaintClip,
                          previous: !inLayer && clipChanged ? oldOuterPaintClip : nil,
                          inner: inLayer || !clipChanged || hasClip, shift: shift)
        if fadeOriginChanged && mode == .visible {
            state.paintFadeOrigin = outerPaintFadeOrigin
            state.hitFadeOrigin = outerFadeOrigin
        }
    }

    /// Hit coordinates are in points, stored as two corners.
    public func shiftedHit(_ rect: SIMD4<Float>) -> SIMD4<Float> {
        rect + SIMD4(ddx, ddy, ddx, ddy)
    }
}

extension PaintKeep {
    public static func shiftInstances(_ commands: inout [RenderInstance], plan: ShiftPlan) {
        var depth = 0
        for i in commands.indices {
            PaintReclip.translate(&commands[i], by: SIMD2(plan.shiftX, plan.shiftY),
                                  outer: plan.outerPaintClip, previous: plan.clipChanged ? plan.oldOuterPaintClip : nil,
                                  inner: plan.flags.contains(.innerClip), depth: &depth)
        }
        assert(depth == 0, "Unbalanced retained layer range")
    }
}

import Foundation
#if canImport(simd)
import simd
#endif

/// Splits large crisp or blurred shadows and hollow border rings into perimeter bands
/// around their hidden interior (`crates/rune/src/runtime/paint/bands.rs`).
internal enum PaintBands {
    /// Minimum hole width and height (device pixels) before splitting into 4 bands pays.
    static let minHole: Float = 96.0

    /// A coincident rounded mask can hide only the part already missing
    /// from the caster. The hole stays inside its fully opaque interior.
    static func ownRoundPreservesOpaqueCaster(_ rect: SIMD4<Float>, radii: SIMD4<Float>,
                                              own: RoundedClipMask?) -> Bool {
        guard let (edges, mask) = own else { return true }
        guard finite(rect), finite(radii), finite(mask), rect.z > 0, rect.w > 0,
              SIMD4(rect.x, rect.y, rect.x + rect.z, rect.y + rect.w) == edges else { return false }
        let limit = min(rect.z, rect.w) * 0.5
        for i in 0..<4 where mask[i] != 0 {
            guard mask[i].sign == radii[i].sign,
                  min(limit, abs(radii[i])) + 0.0001 >= min(limit, abs(mask[i])) else { return false }
        }
        return true
    }

    /// Pushes the outer shadow `inst` of an opaque box at `casterRel` (`[x - inst.rect.x, y -
    /// inst.rect.y, w, h]` in device px) with corner `radii` (negative for Apple continuous corners).
    /// Taking the relative offset directly keeps band `uv`s position-invariant across f32 binades (`59471bc8e`).
    static func pushShadowRel(
        into instances: inout [RenderInstance],
        marks: inout [UInt32],
        inst: RenderInstance,
        casterRel: SIMD4<Float>,
        radii: SIMD4<Float>
    ) {
        // Fractional clipping can uncover a shadow even behind an opaque fill.
        // Recheck the actual quantized mask when re-cutting a retained band.
        guard inst.fade.x == 0, inst.fade.y == 0, inst.fade.z == 0,
              finite(inst.clip), finite(inst.rect), finite(casterRel),
              inst.fade.w == 0 || ownRoundPreservesOpaqueCaster(
                SIMD4(inst.rect.x + casterRel.x, inst.rect.y + casterRel.y, casterRel.z, casterRel.w),
                radii: radii, own: (inst.clip, unpackClipRadii(inst.fade.w))) else {
            instances.append(inst)
            marks.append(0)
            return
        }
        let e = max(
            max(cornerExtent(radii.x), cornerExtent(radii.y)),
            max(cornerExtent(radii.z), cornerExtent(radii.w))
        ) + 1.0
        let x = casterRel.x
        let y = casterRel.y
        let hole = SIMD4<Float>(
            max(x + e, ceilf(inst.clip.x) - inst.rect.x),
            max(y + e, ceilf(inst.clip.y) - inst.rect.y),
            min(x + casterRel.z - e, floorf(inst.clip.z) - inst.rect.x),
            min(y + casterRel.w - e, floorf(inst.clip.w) - inst.rect.y)
        )
        let grow = inst.params.y == KIND_SHADOW ? inst.params.z * 3 + 1 : 1 + inst.params.z * 2
        push(into: &instances, marks: &marks, inst: inst, hole: hole, grow: grow)
    }

    /// Pushes the outer shadow `inst` of an opaque box at `caster` (device px `[x, y, w, h]`)
    /// with corner `radii` (negative for Apple continuous corners).
    static func pushShadow(
        into instances: inout [RenderInstance],
        marks: inout [UInt32],
        inst: RenderInstance,
        caster: SIMD4<Float>,
        radii: SIMD4<Float>
    ) {
        pushShadowRel(
            into: &instances,
            marks: &marks,
            inst: inst,
            casterRel: SIMD4<Float>(caster.x - inst.rect.x, caster.y - inst.rect.y, caster.z, caster.w),
            radii: radii
        )
    }

    /// Pushes a border-only `inst` (clear fill): nothing draws past its ring (`paint/bands.rs:20`).
    static func pushRing(
        into instances: inout [RenderInstance],
        marks: inout [UInt32],
        inst: RenderInstance
    ) {
        let e = max(
            max(cornerExtent(inst.radii.x), cornerExtent(inst.radii.y)),
            max(cornerExtent(inst.radii.z), cornerExtent(inst.radii.w))
        ) + inst.params.x + max(inst.params.z, 0.5) + 1.0
        push(
            into: &instances,
            marks: &marks,
            inst: inst,
            hole: SIMD4<Float>(e, e, inst.rect.z - e, inst.rect.w - e),
            grow: 1.0 + inst.params.z * 2.0
        )
    }

    private static func finite(_ v: SIMD4<Float>) -> Bool {
        v.x.isFinite && v.y.isFinite && v.z.isFinite && v.w.isFinite
    }

    /// Emits `inst` whole, or as up to four disjoint bands around `hole` `[x0, y0, x1, y1]`
    /// relative to `inst.rect` when `hole` is large enough (`paint/bands.rs:28`).
    static func push(
        into instances: inout [RenderInstance],
        marks: inout [UInt32],
        inst: RenderInstance,
        hole: SIMD4<Float>,
        grow: Float
    ) {
        let qx0 = -grow
        let qy0 = -grow
        let qx1 = inst.rect.z + grow
        let qy1 = inst.rect.w + grow
        guard inst.uv == .zero, grow.isFinite, grow >= 0, finite(inst.rect), finite(hole),
              qx1.isFinite, qy1.isFinite, qx1 > 0, qx1 > qx0, qy1 > qy0 else {
            instances.append(inst)
            marks.append(0)
            return
        }
        var hx0 = max(hole.x, qx0)
        let hy0 = max(hole.y, qy0)
        let hx1 = min(hole.z, qx1)
        let hy1 = min(hole.w, qy1)
        // A negative uv.z marks a band. If the left band's right edge is near
        // zero, shrink the skipped region so the negated edge stays negative.
        if hx0 > qx0 && hx0 < 1 { hx0 = 1 }
        guard hx1 - hx0 >= minHole, hy1 - hy0 >= minHole else {
            instances.append(inst)
            marks.append(0)
            return
        }

        func emit(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float) {
            guard x1 > x0, y1 > y0 else { return }
            var band = inst
            band.uv = SIMD4(x0, y0, -x1, y1)
            instances.append(band)
            marks.append(0)
        }
        emit(qx0, qy0, qx1, hy0)
        emit(qx0, hy0, hx0, hy1)
        emit(hx1, hy0, qx1, hy1)
        emit(qx0, hy1, qx1, qy1)
    }
}

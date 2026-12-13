// crates/rune/src/window/surface/damage/scroll/geom.rs
import Foundation

extension InstanceWord {
    public static let rectX = rect
    public static let clipX0 = clip
    public static let clipX1 = clip + 2
}

extension InstancePoints {
    /// Point fields are XY pairs. Widths and UVs used as extents stay fixed.
    @inlinable public func xWordsMask() -> UInt32 { yWordsMask() >> 1 }
    @inlinable public func xyWordsMask() -> UInt32 { xWordsMask() | yWordsMask() }
}

enum ScrollDamage {
    typealias Rect = SIMD4<UInt32> // half-open LTRB
    typealias Size = (UInt32, UInt32)
    typealias Delta = SIMD2<Int32>
    static let layerScopeLimit = 8192

    static func finite(_ v: SIMD4<Float>) -> Bool {
        v.x.isFinite && v.y.isFinite && v.z.isFinite && v.w.isFinite
    }

    /// A mask or blur in an unchanged sidebar need not block a scroll in
    /// another pane. Check the filter support and all enclosed geometry
    /// against both the initial blit and the final copy and repaint regions.
    private static func validateRegions(
        _ instances: [RenderInstance], regions: [Rect], size: Size, prefix: Int, suffixStart: Int
    ) -> (layers: Bool, edgeHazards: Bool)? {
        guard prefix >= 0, prefix <= suffixStart, suffixStart <= instances.count else { return nil }
        func clear(_ b: SIMD4<Float>, pad: Float) -> Bool {
            guard finite(b), pad >= 0, pad.isFinite else { return false }
            if b.z <= b.x || b.w <= b.y { return true }
            func pixel(_ v: Float, _ limit: UInt32) -> UInt32 {
                min(limit, UInt32(exactly: max(0, v)) ?? limit)
            }
            let expanded = Rect(pixel(floorf(b.x - pad), size.0), pixel(floorf(b.y - pad), size.1),
                                pixel(ceilf(b.z + pad), size.0), pixel(ceilf(b.w + pad), size.1))
            return !regions.contains { FrameDamage.intersectRect($0, expanded) != nil }
        }
        func clearFilter(_ q: RenderInstance, pad: Float) -> Bool {
            let r = q.rect, c = q.clip
            guard finite(r), finite(c) else { return false }
            let visible = SIMD4(max(r.x, c.x), max(r.y, c.y), min(r.x+r.z, c.z), min(r.y+r.w, c.w))
            return clear(visible, pad: pad + 1)
        }
        var depth = 0, hasLayers = false, hazards = false
        var hazardDepth: Int?
        var pad: Float = 0
        for (i, q) in instances.enumerated() {
            if i == prefix, hazardDepth != nil { return nil }
            let edge = i < prefix || i >= suffixStart
            switch q.primitiveKind {
            case .layer:
                guard finite(q.rect), finite(q.clip), finite(q.radii), finite(q.fill),
                      q.params.z.isFinite, q.params.z >= 0, q.border.y == 0,
                      !q.isAffineLayer, !q.isPerspectiveLayer else { return nil }
                let plain = q.params.w == 0 || q.params.w == 1
                if hazardDepth != nil || !plain || q.params.z > 0 {
                    guard edge, plain || q.params.w == layerMaskParam || q.params.w == layerFadeStopsParam
                    else { return nil }
                    pad += ceilf(3 * q.params.z) + 2
                    guard clearFilter(q, pad: pad) else { return nil }
                    if hazardDepth == nil { hazardDepth = depth }
                    hazards = true
                }
                depth += 1
                hasLayers = true
            case .layerEnd:
                guard depth > 0 else { return nil }
                depth -= 1
                if hazardDepth == depth {
                    hazardDepth = nil
                    pad = 0
                }
            case .backdropBlur:
                guard edge, q.params.x.isFinite, q.params.x >= 0,
                      clearFilter(q, pad: pad + ceilf(3 * q.params.x) + 2) else { return nil }
                hazards = true
            case .effect, nil: return nil
            default:
                guard finite(q.rect), finite(q.clip) else { return nil }
                if q.params.y == KIND_RECT || q.params.y == KIND_SHADOW, !finite(q.uv) { return nil }
                if hazardDepth != nil {
                    guard let quad = q.damageQuadBounds(), finite(quad) else { return nil }
                    if let b = FrameDamage.boundsFromQuad(quad, clip: q.clip, size: size),
                       !clear(SIMD4<Float>(b), pad: pad) { return nil }
                }
            }
        }
        return depth == 0 ? (hasLayers, hazards) : nil
    }

    static func validate(
        _ instances: [RenderInstance], active: Rect, size: Size, prefix: Int, suffixStart: Int
    ) -> (layers: Bool, edgeHazards: Bool)? {
        validateRegions(instances, regions: [active], size: size, prefix: prefix, suffixStart: suffixStart)
    }

    static func disjointEdgeHazardsClear(
        _ instances: [RenderInstance], regions: [Rect], size: Size, prefix: Int, suffixStart: Int
    ) -> Bool {
        regions.isEmpty || validateRegions(instances, regions: regions, size: size,
                                           prefix: prefix, suffixStart: suffixStart) != nil
    }

    static func validate(_ instances: [RenderInstance]) -> Bool? {
        validateRegions(instances, regions: [], size: (0, 0), prefix: 0, suffixStart: instances.count)?.layers
    }

    enum Axis { case vertical, horizontal, both }

    @inline(__always)
    static func maskedHash(_ q: RenderInstance, skipping mask: UInt32) -> UInt64 {
        // The instance ABI is eight aligned vectors of four 32-bit words.
        // Hashes only select candidates. Matching always verifies all words.
        withUnsafeBytes(of: q) { data in
            var h: UInt64 = 0xcbf2_9ce4_8422_2325
            for i in 0..<32 where mask & (UInt32(1) << i) == 0 {
                h = (h ^ UInt64(data.load(fromByteOffset: 4 * i, as: UInt32.self))) &* 0x0100_0000_01b3
            }
            return h
        }
    }

    static func voteKey(_ q: RenderInstance, _ axis: Axis) -> UInt64 {
        let p = q.points()
        let y = p.yWordsMask() | (1 << InstanceWord.rectY) | (1 << InstanceWord.clipY0) | (1 << InstanceWord.clipY1)
        let x = p.xWordsMask() | (1 << InstanceWord.rectX) | (1 << InstanceWord.clipX0) | (1 << InstanceWord.clipX1)
        return maskedHash(q, skipping: axis == .vertical ? y : (axis == .horizontal ? x : x | y))
    }

    static func noClipHash(_ q: RenderInstance) -> UInt64 {
        maskedHash(q, skipping: 15 << InstanceWord.clip)
    }

    static func flatStyleHash(_ q: RenderInstance) -> UInt64 {
        maskedHash(q, skipping: 15)
    }

    static func moved(_ old: RenderInstance, _ new: RenderInstance, by delta: Delta) -> Bool {
        guard let kind = new.primitiveKind, kind == old.primitiveKind, kind != .layerEnd,
              kind != .effect, kind != .backdropBlur else { return false }
        let dx = Float(delta.x), dy = Float(delta.y)
        guard new.rect.x == old.rect.x + dx, new.rect.y == old.rect.y + dy else { return false }
        var shifted = old
        shifted.translateGeometry(dx: dx, dy: dy)
        shifted.clip = new.clip
        return FrameDamage.instancesBitEqual(shifted, new)
    }

    static func compatible(_ old: SIMD4<Float>, _ new: SIMD4<Float>, _ delta: Delta) -> Bool {
        for i in 0..<4 where old[i] != new[i] && new[i] != old[i] + Float(delta[i % 2]) { return false }
        return true
    }

    private static func reach(_ radius: Float, _ limit: Float) -> Float {
        guard radius.isFinite else { return .infinity }
        return radius < 0 ? cornerExtent(-min(-radius, limit)) : min(radius, limit)
    }

    private static func inset(_ q: RenderInstance) -> SIMD4<Float>? {
        var insets = SIMD4<Float>(repeating: 0.5)
        if q.fade != .zero {
            let f = unpackFade(q.fade)
            guard finite(f.width) else { return nil }
            for edge in 0..<4 where f.offset[edge] < 1 {
                insets[edge] = max(0.5, abs(f.width[edge]))
            }
            if q.fade.w != 0 {
                let radii = unpackClipRadii(q.fade.w)
                let limit = max(0, min(q.clip.z - q.clip.x, q.clip.w - q.clip.y) * 0.5)
                var maximum: Float = 0
                for i in 0..<4 { maximum = max(maximum, reach(radii[i], limit)) }
                guard maximum.isFinite else { return nil }
                for edge in 0..<4 { insets[edge] = max(insets[edge], maximum + 0.5) }
            }
        }
        return insets
    }

    static func safeClip(_ old: RenderInstance, _ new: RenderInstance,
                         _ delta: Delta, _ size: Size) -> Rect? {
        let a = old.clip, b = new.clip
        guard a.z > a.x, a.w > a.y, b.z > b.x, b.w > b.y else { return nil }
        let shifted = a + SIMD4(Float(delta.x), Float(delta.y), Float(delta.x), Float(delta.y))
        var region = Rect(0, 0, size.0, size.1)
        if shifted == b { return region }
        guard let ia = inset(old), let ib = inset(new) else { return nil }
        // When one rounded edge stays still, all four corners can change.
        for i in 0..<4 where new.fade.w != 0 || shifted[i] != b[i] {
            let value: Float
            if i < 2 {
                value = ceilf(max(shifted[i] + ia[i] + 0.5, b[i] + ib[i] + 0.5))
            } else {
                value = floorf(min(shifted[i] - ia[i] - 0.5, b[i] - ib[i] - 0.5))
            }
            let limit = i % 2 == 0 ? size.0 : size.1
            region[i] = min(UInt32(exactly: max(0, value)) ?? limit, limit)
        }
        return region.z > region.x && region.w > region.y ? region : nil
    }

    /// A flat strip can be shifted along its uniform axis even when the
    /// perpendicular axis passes through a stationary border.
    static func stationaryInvariant(_ q: RenderInstance, _ both: Rect, _ delta: Delta) -> Bool {
        let r = q.rect, c = q.clip, b = SIMD4<Float>(both)
        guard q.params.y == KIND_RECT, q.params.z == 0, q.fade == .zero, q.uv == .zero,
              finite(r), finite(c), finite(q.fill), finite(q.border), finite(q.params), finite(q.radii),
              r.z > 0, r.w > 0, q.params.x >= 0, c.z > c.x, c.w > c.y else { return false }
        let maximum = min(r.z, r.w) * 0.5
        let tl = reach(q.radii.x, maximum), tr = reach(q.radii.y, maximum)
        let br = reach(q.radii.z, maximum), bl = reach(q.radii.w, maximum)
        let m = q.params.x + 1
        let cx = b.x >= c.x + 1 && b.z <= c.z - 1 && b.x - c.x >= 0.5 && c.z - b.z >= 0.5
        let cy = b.y >= c.y + 1 && b.w <= c.w - 1 && b.y - c.y >= 0.5 && c.w - b.w >= 0.5
        if cx && cy {
            if b.x >= r.x + max(tl, bl) + m && b.z <= r.x + r.z - max(tr, br) - m
                && b.y >= r.y + m && b.w <= r.y + r.w - m { return true }
            if b.x >= r.x + m && b.z <= r.x + r.z - m
                && b.y >= r.y + max(tl, tr) + m && b.w <= r.y + r.w - max(bl, br) - m { return true }
        }
        let axis = max(tl, tr, br, bl) + q.params.x + 2
        return (delta.x == 0 && cy && b.y >= r.y + axis && b.w <= r.y + r.w - axis)
            || (delta.y == 0 && cx && b.x >= r.x + axis && b.z <= r.x + r.z - axis)
    }

    static func shift(_ r: Rect, _ d: Delta, _ size: Size) -> Rect? {
        func coord(_ x: UInt32, _ delta: Int32, _ cap: UInt32) -> UInt32 {
            min(cap, UInt32(clamping: Int64(x) + Int64(delta)))
        }
        let out = Rect(coord(r.x,d.x,size.0), coord(r.y,d.y,size.1), coord(r.z,d.x,size.0), coord(r.w,d.y,size.1))
        return out.z > out.x && out.w > out.y ? out : nil
    }

    static func clampDestination(_ r: Rect, _ delta: Delta, _ size: Size) -> Rect? {
        guard let valid = shift(Rect(0, 0, size.0, size.1), delta, size) else { return nil }
        return FrameDamage.intersectRect(r, valid)
    }

    /// Streams the clipped footprints inside a bounded, balanced layer.
    /// The visit budget bounds work even for adversarially nested streams.
    static func visit(_ instances: [RenderInstance], _ begin: Int, _ end: Int, _ size: Size,
                      stack: inout [Rect], budget: inout Int, emit: (Rect) -> Void) -> Bool {
        guard begin <= end, instances.indices.contains(begin), instances.indices.contains(end),
              end - begin < budget else { budget = 0; return false }
        budget -= end - begin + 1
        stack.removeAll(keepingCapacity: true)
        let viewport = Rect(0, 0, size.0, size.1)
        for i in begin...end {
            let q = instances[i]
            if q.params.y == KIND_LAYER {
                let next = FrameDamage.clipBounds(q.clip, size: size)
                stack.append(FrameDamage.intersectRect(stack.last ?? viewport, next) ?? .zero)
            } else if q.params.y == KIND_LAYER_END {
                guard stack.popLast() != nil else { return false }
                continue
            }
            if let bounds = FrameDamage.instanceBounds(q, size: size),
               let r = FrameDamage.intersectRect(bounds, stack.last ?? viewport) { emit(r) }
        }
        return stack.isEmpty
    }
}

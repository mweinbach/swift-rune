/// Maximum number of circular holes carried by one uniform record.
public let MAX_INLINE_CUTOUT_HOLES = 4

/// Ownership of an inline leaf draw by a sequence of nested cutout scopes.
public enum InlineCutout: Equatable, Sendable {
    case none
    case root(UInt32)
    case child
}

/// Four `[cx, cy, innerRadius, outerRadius]` device-pixel records, kept
/// contiguous so an inline draw needs no heap allocation or shader repacking.
@frozen public struct InlineCutoutHoles: RandomAccessCollection, MutableCollection, Equatable, Sendable {
    @usableFromInline var h0 = SIMD4<Float>.zero
    @usableFromInline var h1 = SIMD4<Float>.zero
    @usableFromInline var h2 = SIMD4<Float>.zero
    @usableFromInline var h3 = SIMD4<Float>.zero

    public init() {}
    public var startIndex: Int { 0 }
    public var endIndex: Int { MAX_INLINE_CUTOUT_HOLES }
    public subscript(_ index: Int) -> SIMD4<Float> {
        get {
            switch index {
            case 0: h0
            case 1: h1
            case 2: h2
            case 3: h3
            default: preconditionFailure("Inline cutout index out of bounds")
            }
        }
        set {
            switch index {
            case 0: h0 = newValue
            case 1: h1 = newValue
            case 2: h2 = newValue
            case 3: h3 = newValue
            default: preconditionFailure("Inline cutout index out of bounds")
            }
        }
    }
}

@frozen public struct InlineCutoutUniforms: Equatable, Sendable {
    public let layerClip: SIMD4<Float>
    public let layerFade: SIMD4<UInt32>
    public let holeMeta: SIMD4<UInt32>
    public let holes: InlineCutoutHoles
}

public struct InlineCutoutDraw: Equatable, Sendable {
    public let layerInstance: UInt32
    public let leafInstance: UInt32
    public let leafIsImage: Bool
    public let imagePage: UInt32
    public let layerClip: SIMD4<Float>
    public let layerFade: SIMD4<UInt32>
    public let holeCount: UInt8
    public let holes: InlineCutoutHoles

    public func toUniforms() -> InlineCutoutUniforms {
        InlineCutoutUniforms(layerClip: layerClip, layerFade: layerFade,
                            holeMeta: SIMD4(UInt32(holeCount), 0, 0, 0), holes: holes)
    }

    /// Each matching scope has exactly one child. Nested scopes may add a
    /// hole, but only the outer scope may clip or fade the leaf.
    static func match(_ instances: [RenderInstance], begin: Int, end: Int) -> Self? {
        guard begin >= 0, end < instances.count, end > begin, end - begin <= MAX_INLINE_CUTOUT_HOLES * 2,
              (end - begin).isMultiple(of: 2) else { return nil }
        let count = (end - begin) / 2
        let layer = instances[begin], leaf = instances[begin + count]
        let isImage = leaf.params.y == KIND_IMAGE
        guard isImage || leaf.params.y == KIND_RECT else { return nil }
        var holes = InlineCutoutHoles()
        for offset in 0..<count {
            let inst = instances[begin + offset]
            let h = inst.radii
            guard inst.params == SIMD4(0, KIND_LAYER, 0, 0), inst.border.y == 0,
                  inst.fill.w >= 1, inst.fill.w.isFinite, h.w > 0, h.x.isFinite, h.y.isFinite, h.z.isFinite, h.w.isFinite,
                  offset == 0 || (inst.clip == NO_CLIP && inst.fade == .zero),
                  instances[end - offset].params.y == KIND_LAYER_END else { return nil }
            holes[offset] = h
        }
        return Self(layerInstance: UInt32(begin), leafInstance: UInt32(begin + count), leafIsImage: isImage,
                    imagePage: isImage ? UInt32(exactly: leaf.params.x) ?? 0 : 0, layerClip: layer.clip,
                    layerFade: layer.fade, holeCount: UInt8(count), holes: holes)
    }
}

/// Resolve simple cutout chains in painter order. Hardware surfaces are
/// separate submissions in that order, and cannot be folded into a leaf.
public func detectInlineCutouts(
    _ plan: inout [LayerPlanScope], instances: [RenderInstance], surfacePositions: [UInt32] = [],
    excluding: Set<UInt32> = [], out: inout [InlineCutoutDraw]
) {
    out.removeAll(keepingCapacity: true)
    for i in plan.indices { plan[i].inlineCutout = .none }
    for index in plan.indices {
        let outer = plan[index]
        guard outer.inlineCutout == .none, outer.hole.w > 0,
              let draw = InlineCutoutDraw.match(instances, begin: Int(outer.begin), end: Int(outer.end)),
              index + Int(draw.holeCount) <= plan.count else { continue }
        if let parent = outer.parent, !plan.indices.contains(parent) || plan[parent].blend == .plusLighter { continue }
        if surfacePositions.contains(where: { $0 > outer.begin && $0 <= outer.end }) { continue }
        let range = index..<(index + Int(draw.holeCount))
        guard range.allSatisfy({ cursor in
            let scope = plan[cursor], offset = UInt32(cursor - index)
            return scope.planned == .inline && scope.hole == draw.holes[cursor - index]
                && scope.begin == outer.begin + offset && scope.end == outer.end - offset
                && (cursor == index || scope.parent == cursor - 1)
                && scope.cache == nil && !scope.shader && scope.opacity == 1 && scope.blend == .sourceOver
                && scope.blendMode.isNormal && !scope.isolated && scope.blur == 0 && scope.transform == nil && !excluding.contains(scope.begin)
        }) else { continue }
        plan[index].inlineCutout = .root(UInt32(out.count))
        out.append(draw)
        for child in range.dropFirst() { plan[child].inlineCutout = .child }
    }
}

extension InlineCutoutDraw {
    /// Keep side tables and native-surface insertion points out of leaf
    /// replacement even for frames assembled by a custom compositor.
    static func prepare(_ frame: RenderFrame, plan: inout [LayerPlanScope]) -> [Self] {
        guard plan.contains(where: { $0.hole.w > 0 }) else { return [] }
        var excluded = Set<UInt32>()
        for d in frame.layerMasks { excluded.insert(d.layerInstance) }
        for d in frame.layerMotionBlurs { excluded.insert(d.layerInstance) }
        for d in frame.layerScrollFadeBlurs { excluded.insert(d.layerInstance) }
        for d in frame.layerDropShadows { excluded.insert(d.layerInstance) }
        var draws: [Self] = []
        detectInlineCutouts(&plan, instances: frame.instances,
                            surfacePositions: frame.surfaces.map { $0.beforeInstance },
                            excluding: excluded, out: &draws)
        return draws
    }
}

import Foundation
#if os(Android)
import Android
#endif
import RuneRef

/// Bounded, back-to-front visibility for the production instance stream.
/// Indices remain stable for surfaces, capture marks, GPU slots and effects.
/// The covering index is retained so a partial draw stops culling at its own end.
public struct InstanceOcclusion: Sendable {
    public static let visible = UInt32.max
    public static let maxOccluders = 16
    public static let maxBlurGuards = 16
    public static let minimumArea: Float = 4096
    private static let maxCoordinate: Float = 1_000_000
    private typealias Box = SIMD4<Float>

    private struct Cover {
        var index: UInt32
        var box: Box
        var area: Float { (box.z - box.x) * (box.w - box.y) }
    }

    public private(set) var occludedBy: [UInt32] = []
    public private(set) var culledCount: Int = 0
    private var layerEnds: [Int] = []
    public private(set) var surfaceFences: [UInt32] = []
    public private(set) var builtLength = 0
    public private(set) var rebuilds: UInt64 = 0
    public private(set) var isValid = false
    public var isEmpty: Bool { occludedBy.isEmpty }
    public var heapBytes: Int {
        DamageMemory.bytes(occludedBy) + DamageMemory.bytes(surfaceFences) + DamageMemory.bytes(layerEnds)
    }

    public init() {}

    public func coveringIndex(for index: Int) -> UInt32? {
        guard occludedBy.indices.contains(index), occludedBy[index] != Self.visible else { return nil }
        return occludedBy[index]
    }

    public mutating func invalidate() {
        isValid = false
        builtLength = 0
        occludedBy.removeAll(keepingCapacity: true)
        layerEnds.removeAll(keepingCapacity: true)
        culledCount = 0
    }

    public mutating func giveBack() {
        invalidate()
        occludedBy = []
        surfaceFences = []
        layerEnds = []
    }

    public mutating func trimUnused() {
        DamageMemory.trim(&occludedBy, floor: 1024)
        DamageMemory.trim(&surfaceFences, floor: 16)
        DamageMemory.trim(&layerEnds, floor: 32)
    }

    public func forEachVisible(in span: Range<Int>, cullEnd: Int, _ draw: (Range<Int>) -> Void) {
        guard !span.isEmpty else { return }
        guard isValid, !isEmpty, span.lowerBound >= 0 else { draw(span); return }
        let fence = UInt32(clamping: cullEnd)
        let end = min(span.upperBound, occludedBy.count)
        var index = span.lowerBound
        while index < end {
            while index < end && occludedBy[index] < fence { index += 1 }
            let first = index
            while index < end && occludedBy[index] >= fence { index += 1 }
            if first < index { draw(first..<index) }
        }
        if index < span.upperBound { draw(index..<span.upperBound) }
    }

    /// Reuse a valid visibility map if all changed slots leave coverage and
    /// candidate bounds intact. Only a certified unchanged prefix may be skipped.
    mutating func update(previous: InstanceUploadBaseline?, instances: [RenderInstance],
                         spans: [Range<Int>], fences: [UInt32], knownPreserved: Bool = false) {
        let normalized = Self.normalizedFences(fences)
        if let previous, previous.occlusion.isValid, previous.occlusion.builtLength == previous.count,
           previous.occlusion.surfaceFences == normalized {
            self = previous.occlusion
            if previous.count == instances.count {
                if spans.isEmpty || knownPreserved { return }
                if let held = previous.shadow, spans.allSatisfy({ range in
                    range.allSatisfy { Self.preservesOcclusion(old: held[$0], new: instances[$0]) }
                }) { return }
            }
            if isEmpty, let held = previous.shadow {
                let first = min(spans.first?.lowerBound ?? instances.count, min(previous.count, instances.count))
                if tryKeepEmptyTail(previous: held, instances: instances, firstChanged: first) { return }
            }
        }
        rebuild(instances, fences: normalized)
    }

    mutating func tryKeepEmptyTail(previous: [RenderInstance], instances: [RenderInstance], firstChanged: Int) -> Bool {
        guard isValid, isEmpty, culledCount == 0, builtLength == previous.count,
              firstChanged >= 0, firstChanged <= min(previous.count, instances.count),
              !previous[firstChanged...].contains(where: Self.breaksEmptyTail),
              !instances[firstChanged...].contains(where: Self.breaksEmptyTail) else { return false }
        builtLength = instances.count
        return true
    }

    private static func normalizedFences(_ raw: [UInt32]) -> [UInt32] {
        guard raw.count > 1 else { return raw }
        var result: [UInt32] = []
        for fence in raw.sorted() where result.last != fence { result.append(fence) }
        return result
    }

    public mutating func rebuild(_ instances: [RenderInstance], fences: [UInt32] = []) {
        invalidate()
        surfaceFences.removeAll(keepingCapacity: true)
        surfaceFences.append(contentsOf: Self.normalizedFences(fences))
        isValid = true
        rebuilds &+= 1
        builtLength = instances.count
        guard instances.count > 1, UInt64(instances.count) < UInt64(Self.visible) else { return }
        var occluders: [Cover] = []
        var guards: [Cover] = []
        var fence = surfaceFences.count
        while fence > 0 && surfaceFences[fence - 1] >= instances.count { fence -= 1 }
        for i in instances.indices.reversed() {
            while fence > 0 && surfaceFences[fence - 1] > i {
                fence -= 1
                occluders.removeAll(keepingCapacity: true)
                guards.removeAll(keepingCapacity: true)
            }
            let instance = instances[i]
            guard let kind = instance.primitiveKind else { continue }
            switch kind {
            case .layerEnd, .layer, .effect:
                guards.removeAll(keepingCapacity: true)
                occluders.removeAll(keepingCapacity: true)
                if kind == .layerEnd { layerEnds.append(i) }
                if kind == .layer {
                    let end = layerEnds.popLast() ?? instances.count - 1
                    let tag = instance.params.w
                    if !isEmpty && (instance.layerIsolated || instance.layerBlend == .plusLighter || instance.layerBlendMode != .normal
                        || tag == layerShaderParam || tag == layerMaskParam || tag == layerMotionBlurParam
                        || tag == layerScrollFadeBlurParam || tag == layerDropShadowParam) {
                        for j in i...end where occludedBy[j] != Self.visible {
                            occludedBy[j] = Self.visible
                            culledCount -= 1
                        }
                    }
                }
            case .backdropBlur:
                guard !occluders.isEmpty else { continue }
                if let reach = Self.blurSourceReach(instance) {
                    guard occluders.contains(where: { Self.overlaps($0.box, reach) }) else { continue }
                    if guards.count < Self.maxBlurGuards {
                        guards.append(Cover(index: UInt32(i), box: reach))
                        continue
                    }
                }
                guards.removeAll(keepingCapacity: true)
                occluders.removeAll(keepingCapacity: true)
            default:
                if !occluders.isEmpty, let bounds = Self.candidateBounds(instance),
                   let covering = Self.covering(occluders, guards: guards, bounds: bounds) {
                    if isEmpty {
                        occludedBy.append(contentsOf: repeatElement(Self.visible, count: instances.count))
                    }
                    occludedBy[i] = covering
                    culledCount += 1
                }
                if let box = Self.opaqueBox(instance) {
                    Self.insert(Cover(index: UInt32(i), box: box), into: &occluders, guards: guards)
                }
            }
        }
        if culledCount == 0 { occludedBy.removeAll(keepingCapacity: true) }
    }

    private static func covering(_ covers: [Cover], guards: [Cover], bounds: Box) -> UInt32? {
        for cover in covers where contains(cover.box, bounds) {
            if !guards.contains(where: { $0.index < cover.index && overlaps(bounds, $0.box) }) {
                return cover.index
            }
        }
        return nil
    }

    private static func insert(_ candidate: Cover, into covers: inout [Cover], guards: [Cover]) {
        covers.removeAll { contains(candidate.box, $0.box) }
        let index: Int
        if covers.count < maxOccluders {
            index = covers.count
            covers.append(candidate)
        } else {
            guard covering(covers, guards: guards, bounds: candidate.box) == nil,
                  let smallest = covers.indices.min(by: { covers[$0].area < covers[$1].area }),
                  candidate.area >= covers[smallest].area else { return }
            index = smallest
            covers[index] = candidate
        }
        if index > 0 && covers[index].area > covers[0].area { covers.swapAt(0, index) }
    }

    public static func preservesOcclusion(old: RenderInstance, new: RenderInstance) -> Bool {
        guard old.primitiveKind == new.primitiveKind else { return false }
        switch old.primitiveKind {
        case nil: return true
        case .layer, .layerEnd, .effect, .backdropBlur: return false
        default:
            return candidateBounds(old) == candidateBounds(new)
                && (old.primitiveKind != .rect || opaqueBox(old) == opaqueBox(new))
        }
    }

    static func breaksEmptyTail(_ instance: RenderInstance) -> Bool {
        switch instance.primitiveKind {
        case .layer, .layerEnd: return true
        case .rect: return opaqueBox(instance) != nil
        default: return false
        }
    }

    private static func finite(_ box: Box) -> Bool {
        box.x.isFinite && box.y.isFinite && box.z.isFinite && box.w.isFinite
    }

    private static func contains(_ a: Box, _ b: Box) -> Bool {
        a.x <= b.x && a.y <= b.y && a.z >= b.z && a.w >= b.w
    }

    private static func overlaps(_ a: Box, _ b: Box) -> Bool {
        a.x <= b.z && a.z >= b.x && a.y <= b.w && a.w >= b.y
    }

    private static func intersection(_ a: Box, _ b: Box) -> Box {
        Box(max(a.x, b.x), max(a.y, b.y), min(a.z, b.z), min(a.w, b.w))
    }

    private static func blurSourceReach(_ instance: RenderInstance) -> Box? {
        let r = instance.rect
        guard instance.params.x.isFinite, finite(r) else { return nil }
        let reach = max(0, instance.params.x) * 3 + 2
        let box = Box(floor(min(r.x, r.x + r.z) - reach) - 1,
                      floor(min(r.y, r.y + r.w) - reach) - 1,
                      ceil(max(r.x, r.x + r.z) + reach) + 1,
                      ceil(max(r.y, r.y + r.w) + reach) + 1)
        return finite(box) ? box : nil
    }

    public static func candidateBounds(_ instance: RenderInstance) -> SIMD4<Float>? {
        guard let kind = instance.primitiveKind, kind != .glyph || instance.params.w >= 0,
              finite(instance.rect), finite(instance.params), finite(instance.clip),
              !(kind == .rect || kind == .shadow) || finite(instance.uv),
              instance.rect.z >= 0, instance.rect.w >= 0, var bounds = instance.quadBounds(),
              finite(bounds), bounds.z >= bounds.x, bounds.w >= bounds.y else { return nil }
        let fringe = Box(-1, -1, 1, 1)
        if kind == .glyph && instance.params.x != 0 { bounds += fringe }
        let box = intersection(bounds, instance.clip + fringe)
        return finite(box) && box.z > box.x && box.w > box.y ? box : nil
    }

    private enum Trim { case both, vertical, horizontal }

    private static func inscribed(_ edges: Box, radii: Box, margin: Float, trim: Trim) -> Box {
        let limit = min(edges.z - edges.x, edges.w - edges.y) * 0.5
        func reach(_ radius: Float) -> Float { cornerExtent(max(-limit, min(limit, radius))) }
        let tl = reach(radii.x), tr = reach(radii.y), br = reach(radii.z), bl = reach(radii.w)
        let x0 = trim == .vertical ? 0 : max(tl, bl)
        let y0 = trim == .horizontal ? 0 : max(tl, tr)
        let x1 = trim == .vertical ? 0 : max(tr, br)
        let y1 = trim == .horizontal ? 0 : max(bl, br)
        return Box(edges.x + x0 + margin, edges.y + y0 + margin,
                   edges.z - x1 - margin, edges.w - y1 - margin)
    }

    /// Largest guaranteed opaque rectangular core. A rounded sheet may still
    /// occlude its full horizontal interior below the corner arcs. Never use
    /// borders, fades, soft edges, slanted quads or outline strips as covers.
    public static func opaqueBox(_ instance: RenderInstance) -> SIMD4<Float>? {
        let r = instance.rect, uv = instance.uv, clip = instance.clip
        guard instance.params.y == KIND_RECT, instance.fill.w == 1, instance.params.z == 0,
              instance.fade == .zero, r.z > 0, r.w > 0, r.z * r.w >= minimumArea,
              finite(r), finite(instance.radii), finite(instance.fill), finite(instance.border),
              finite(instance.params), finite(uv), finite(clip), uv.z >= 0,
              uv.z != 0 || uv.w >= 0 else { return nil }
        let outer = Box(r.x, r.y, r.x + r.z, r.y + r.w)
        guard abs(outer.x) <= maxCoordinate, abs(outer.y) <= maxCoordinate,
              abs(outer.z) <= maxCoordinate, abs(outer.w) <= maxCoordinate else { return nil }
        let border = instance.params.x
        let clipped = clip + Box(1, 1, -1, -1)

        func trimmed(_ trim: Trim) -> Box? {
            let core: Box
            if uv == .zero {
                core = inscribed(outer, radii: instance.radii, margin: max(0, border) + 1, trim: trim)
            } else {
                guard border > 0, uv.x >= 0, uv.y >= 0, uv.z >= 0, uv.w >= 0 else { return nil }
                let inner = outer + Box(uv.w, uv.x, -uv.y, -uv.z)
                guard inner.z > inner.x, inner.w > inner.y else { return nil }
                let cuts = Box(max(uv.x, uv.w), max(uv.x, uv.y), max(uv.z, uv.y), max(uv.z, uv.w))
                var radii = instance.radii
                for i in 0..<4 {
                    let reduced = max(0, abs(radii[i]) - cuts[i])
                    radii[i] = radii[i] < 0 ? -reduced : reduced
                }
                core = intersection(inscribed(outer, radii: instance.radii, margin: 1, trim: trim),
                                    inscribed(inner, radii: radii, margin: 1, trim: trim))
            }
            let box = intersection(core, clipped)
            guard finite(box), box.z > box.x, box.w > box.y, box.x - clip.x >= 0.5, clip.z - box.z >= 0.5,
                  box.y - clip.y >= 0.5, clip.w - box.w >= 0.5 else { return nil }
            let area = (box.z - box.x) * (box.w - box.y)
            return area.isFinite && area >= minimumArea ? box : nil
        }
        guard instance.radii != .zero else { return trimmed(.both) }
        let vertical = trimmed(.vertical), horizontal = trimmed(.horizontal)
        guard let v = vertical, let h = horizontal else { return vertical ?? horizontal }
        return (v.z - v.x) * (v.w - v.y) >= (h.z - h.x) * (h.w - h.y) ? v : h
    }
}

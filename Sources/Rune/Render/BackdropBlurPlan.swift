import Foundation

extension BackdropBlurSchedule {
    public static let maxBatchMembers = 32

    public struct Plan: Equatable, Sendable {
        public var levels: Int
        public var share: Float
        /// Full-resolution screen edges of the source sample footprint.
        public var region: SIMD4<Float>
        /// Origin on the coarsest mip's grid. Keep this stable while scrolling.
        public var origin: SIMD2<Float>
        /// Half-resolution texels, rounded up to the pyramid step.
        public var size: SIMD2<UInt32>

        public init(levels: Int, share: Float, region: SIMD4<Float>, origin: SIMD2<Float>, size: SIMD2<UInt32>) {
            self.levels = levels
            self.share = share
            self.region = region
            self.origin = origin
            self.size = size
        }
    }

    public struct Input: Equatable, Sendable {
        public var at: Int
        public var target: Int?
        public var batchable: Bool
        public var plan: Plan

        public init(at: Int, target: Int? = nil, batchable: Bool = true, plan: Plan) {
            self.at = at
            self.target = target
            self.batchable = batchable
            self.plan = plan
        }
    }

    public struct Tile: Equatable, Sendable {
        public var origin: SIMD2<Float>
        public var tileOrigin: SIMD2<UInt32>
        public var tileSize: SIMD2<UInt32>
    }

    public struct PackedBatch: Equatable, Sendable {
        public var tiles: [Tile]
        public var totalSize: SIMD2<UInt32>
    }

    public struct BatchGroup: Equatable, Sendable {
        public var members: [Int]
        public var tiles: [Tile]
        public var totalSize: SIMD2<UInt32>
    }

    public enum LayerStep: Equatable, Sendable {
        case skip(end: Int)
        case inline
        case composite(end: Int, bounds: SIMD4<Float>)
        case barrier
    }

    private static func area(_ dimensions: SIMD2<UInt32>) -> UInt64 {
        UInt64(dimensions.x) * UInt64(dimensions.y)
    }

    private static func multiplying(_ x: UInt64, _ factor: UInt64) -> UInt64 {
        let (result, overflow) = x.multipliedReportingOverflow(by: factor)
        return overflow ? .max : result
    }

    private static func rounded(_ x: UInt32) -> UInt32 {
        let unit = UInt64(step)
        return UInt32(clamping: (UInt64(x) + unit - 1) / unit * unit)
    }

    private static func texels(_ span: Float) -> UInt32 {
        let half = ceilf(span * 0.5)
        guard half > 0 else { return UInt32(step) }
        return max(UInt32(step), rounded(UInt32(exactly: half) ?? .max))
    }

    /// Retain a convenient nearby allocation unless carrying either its
    /// area or the second dimension would exceed four times today's need.
    public static func pyramidTargetSize(have: SIMD2<UInt32>?, need: SIMD2<UInt32>,
                                         cap: SIMD2<UInt32>) -> SIMD2<UInt32> {
        let floor = UInt32(step)
        let minimum = SIMD2(max(need.x, floor), max(need.y, floor))
        let limit = multiplying(area(minimum), 4)
        guard let have, area(have) <= limit else { return minimum }
        let grown = SIMD2(max(min(have.x, cap.x), minimum.x), max(min(have.y, cap.y), minimum.y))
        return area(grown) > limit ? minimum : grown
    }

    public static func pyramidCap(need: SIMD2<UInt32>, maxDimension: UInt32) -> SIMD2<UInt32> {
        SIMD2(max(need.x, maxDimension), max(need.y, maxDimension))
    }

    public static func packAreaLimit(viewport: (UInt32, UInt32), maxDimension: UInt32) -> (UInt32, UInt64) {
        let unit = UInt32(step)
        let maximum = maxDimension / unit * unit
        func extent(_ n: UInt32) -> UInt32 { rounded(n / 2 + n % 2 + unit) }
        let window = area(SIMD2(extent(viewport.0), extent(viewport.1)))
        let floor = UInt64(step * step * 16)
        return (maximum, min(max(multiplying(window, 2), floor), UInt64(maximum) * UInt64(maximum)))
    }

    public static func planRegion(_ item: RenderInstance, viewport: (UInt32, UInt32)) -> Plan? {
        let sigma = item.params.x, box = item.rect
        guard sigma.isFinite, FrameDamage.finite(box) else { return nil }
        let (count, share) = levels(sigma: sigma)
        let support = min(max(0, sigma), sigmas[count]) * 3 + 2
        let region = SIMD4(max(box.x - support, 0), max(box.y - support, 0),
                           min(box.x + box.z + support, Float(viewport.0)),
                           min(box.y + box.w + support, Float(viewport.1)))
        guard region.z > region.x, region.w > region.y else { return nil }
        let alignment = Float(2 << count)
        let origin = SIMD2(floorf(region.x / alignment) * alignment, floorf(region.y / alignment) * alignment)
        let size = SIMD2(texels(region.z - origin.x), texels(region.w - origin.y))
        return Plan(levels: count, share: share, region: region, origin: origin, size: size)
    }

    /// Half-open texel edges with two extra taps on each side. Even the
    /// smallest pyramid level has at least one writable texel.
    public static func levelScissor(region: SIMD4<Float>, origin: SIMD2<Float>,
                                    pyramid: SIMD2<UInt32>, mip: Int) -> SIMD4<UInt32> {
        let m = min(max(0, mip), mips - 1)
        let scale = Float(2 << m)
        let w = max(1, pyramid.x >> m), h = max(1, pyramid.y >> m)
        func clamp(_ value: Float, _ limit: UInt32) -> UInt32 {
            guard value > 0 else { return 0 }
            if value >= Float(limit) { return limit }
            return UInt32(value)
        }
        let x = clamp(floorf((region.x - origin.x) / scale) - 2, w - 1)
        let y = clamp(floorf((region.y - origin.y) / scale) - 2, h - 1)
        let right = clamp(max(0, ceilf((region.z - origin.x) / scale)) + 2, w)
        let bottom = clamp(max(0, ceilf((region.w - origin.y) / scale)) + 2, h)
        return SIMD4(x, y, max(right, x + 1), max(bottom, y + 1))
    }

    /// Driver scissor in XYWH form. A packed tile cannot bleed into the
    /// neighboring tile even when a level's guard texels reach its edge.
    public static func tileLevelScissor(region: SIMD4<Float>, tile: Tile, pyramid: SIMD2<UInt32>,
                                        batched: Bool, mip: Int) -> SIMD4<UInt32> {
        let edges = levelScissor(region: region, origin: tile.origin, pyramid: batched ? tile.tileSize : pyramid, mip: mip)
        let m = min(max(0, mip), mips - 1)
        let x = batched ? tile.tileOrigin.x >> m : 0
        let y = batched ? tile.tileOrigin.y >> m : 0
        return SIMD4(UInt32(clamping: UInt64(x) + UInt64(edges.x)), UInt32(clamping: UInt64(y) + UInt64(edges.y)),
                     edges.z - edges.x, edges.w - edges.y)
    }

    public static func compositeWithinViewport(_ item: RenderInstance, layerOrigin: SIMD2<Float>,
                                               layerSize: SIMD2<UInt32>, viewport: (UInt32, UInt32)) -> Bool {
        let r = item.rect, c = item.clip
        guard FrameDamage.finite(r), FrameDamage.finite(c), layerOrigin.x.isFinite, layerOrigin.y.isFinite else {
            return false
        }
        func edge(_ v: Float, _ axis: Int) -> Float {
            min(max(v - layerOrigin[axis], 0), Float(layerSize[axis])).rounded(.towardZero)
        }
        let x0 = edge(floorf(max(r.x, c.x)), 0), y0 = edge(floorf(max(r.y, c.y)), 1)
        let x1 = edge(ceilf(min(r.x + r.z, c.z)), 0), y1 = edge(ceilf(min(r.y + r.w, c.w)), 1)
        if x1 <= x0 || y1 <= y0 { return true }
        return layerOrigin.x + x0 >= 0 && layerOrigin.y + y0 >= 0 &&
            layerOrigin.x + x1 <= Float(viewport.0) && layerOrigin.y + y1 <= Float(viewport.1)
    }

    private static func tile(_ plan: Plan, x: UInt32, y: UInt32) -> Tile {
        let alignment = Float(2 << min(max(plan.levels, 0), mips - 1))
        let origin = plan.origin - SIMD2(x > 0 ? alignment : 0, y > 0 ? alignment : 0)
        let size = SIMD2(texels(plan.region.z - origin.x + alignment), texels(plan.region.w - origin.y + alignment))
        return Tile(origin: origin, tileOrigin: SIMD2(x, y), tileSize: size)
    }

    private static func shelfPack(_ plans: [Plan], width: UInt32, frameNeed: SIMD2<UInt32>,
                                  maxDimension: UInt32, maxArea: UInt64) -> PackedBatch? {
        var x: UInt32 = 0, y: UInt32 = 0, rowHeight: UInt32 = 0, used: UInt32 = 0
        var tiles: [Tile] = []
        tiles.reserveCapacity(plans.count)
        for p in plans {
            var next = tile(p, x: x, y: y)
            if x > 0 && UInt64(x) + UInt64(next.tileSize.x) > UInt64(width) {
                y += rowHeight
                x = 0
                rowHeight = 0
                next = tile(p, x: x, y: y)
            }
            guard next.tileSize.x <= maxDimension - x, next.tileSize.y <= maxDimension - y else { return nil }
            tiles.append(next)
            x += next.tileSize.x
            used = max(used, x)
            rowHeight = max(rowHeight, next.tileSize.y)
        }
        let height = y + rowHeight
        guard area(SIMD2(max(used, frameNeed.x), max(height, frameNeed.y))) <= maxArea else { return nil }
        return PackedBatch(tiles: tiles, totalSize: SIMD2(used, height))
    }

    private static func single(_ plan: Plan) -> PackedBatch {
        PackedBatch(tiles: [Tile(origin: plan.origin, tileOrigin: .zero, tileSize: plan.size)], totalSize: plan.size)
    }

    public static func packBatch(_ plans: [Plan], frameNeed: SIMD2<UInt32>,
                                 maxDimension: UInt32, maxArea: UInt64) -> PackedBatch? {
        guard !plans.isEmpty else { return nil }
        if plans.count == 1 { return single(plans[0]) }
        let unit = UInt32(step), limit = maxDimension / unit * unit
        guard limit >= unit else { return nil }
        var widest = unit, sum: UInt32 = 0, total: UInt64 = 0
        for (i, plan) in plans.enumerated() {
            let horizontal = tile(plan, x: i > 0 ? unit : 0, y: 0).tileSize
            let vertical = tile(plan, x: 0, y: i > 0 ? unit : 0).tileSize
            widest = max(widest, vertical.x)
            sum = UInt32(clamping: UInt64(sum) + UInt64(horizontal.x))
            let (combined, overflow) = total.addingReportingOverflow(area(horizontal))
            total = overflow ? .max : combined
        }
        guard widest <= limit else { return nil }
        let root = UInt32(min(ceil(sqrt(Double(total))), Double(limit)))
        let widths = [widest, min(sum, limit), min(max(rounded(root), widest), limit),
                      min(max(frameNeed.x, widest), limit)]
        func metrics(_ batch: PackedBatch) -> (UInt64, UInt64, UInt32, Bool) {
            let dim = batch.totalSize
            let w = max(dim.x, frameNeed.x), h = max(dim.y, frameNeed.y)
            let compact = UInt64(max(w, h)) <= UInt64(min(w, h)) * 4
            return (area(SIMD2(w, h)), area(dim), max(dim.x, dim.y), compact)
        }
        func better(_ a: PackedBatch, _ b: PackedBatch) -> Bool {
            let (combined, own, side, compact) = metrics(a)
            let (oldCombined, oldOwn, oldSide, oldCompact) = metrics(b)
            if compact != oldCompact {
                if compact && multiplying(combined, 4) <= multiplying(oldCombined, 5) { return true }
                if oldCompact && multiplying(oldCombined, 4) <= multiplying(combined, 5) { return false }
            }
            return (combined, own, side) < (oldCombined, oldOwn, oldSide)
        }
        var best: PackedBatch?
        for (i, width) in widths.enumerated() where !widths[..<i].contains(width) {
            guard let layout = shelfPack(plans, width: width, frameNeed: frameNeed, maxDimension: limit,
                                         maxArea: maxArea) else { continue }
            if let old = best, !better(layout, old) { continue }
            best = layout
        }
        return best
    }

    static func overlap(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Bool {
        !(a.z <= b.x || a.x >= b.z || a.w <= b.y || a.y >= b.w)
    }

    /// A compact summary avoids rescanning large gaps when the next blur
    /// doesn't overlap their union. A union hit is refined against each write.
    private struct Gap {
        var barrier = false
        var union: SIMD4<Float>?
        var writes: [SIMD4<Float>] = []

        mutating func add(_ r: SIMD4<Float>) {
            guard r.z > r.x && r.w > r.y else { return }
            writes.append(r)
            if let a = union {
                union = SIMD4(min(a.x, r.x), min(a.y, r.y), max(a.z, r.z), max(a.w, r.w))
            } else { union = r }
        }

        func touches(_ region: SIMD4<Float>) -> Bool {
            if barrier { return true }
            guard let union, overlap(union, region) else { return false }
            return writes.contains { overlap($0, region) }
        }
    }

    private static func summarize(_ start: Int, _ end: Int, instances: [RenderInstance], surfaces: [Int],
                                  layerAt: (Int) -> LayerStep?) -> Gap {
        let blocked = Gap(barrier: true)
        guard start >= 0 && start <= end && end <= instances.count,
              !surfaces.contains(where: { $0 > start && $0 <= end }) else { return blocked }
        var result = Gap(), index = start
        while index < end {
            let item = instances[index]
            switch item.primitiveKind {
            case .layer:
                switch layerAt(index) {
                case let .skip(last) where last >= index:
                    index = min(end - 1, last) + 1
                case .inline: index += 1
                case let .composite(last, b) where last >= index:
                    guard FrameDamage.finite(b) else { return blocked }
                    result.add(b)
                    index = min(end - 1, last) + 1
                default: return blocked
                }
            case .effect: return blocked
            case .layerEnd: index += 1
            default:
                if let r = item.damageQuadBounds() {
                    let c = item.clip
                    guard FrameDamage.finite(r) && FrameDamage.finite(c) else { return blocked }
                    result.add(SIMD4(max(r.x - 1, c.x - 1), max(r.y - 1, c.y - 1),
                                     min(r.z + 1, c.z + 1), min(r.w + 1, c.w + 1)))
                }
                index += 1
            }
        }
        return result
    }

    /// Groups only effects reading an unchanged source footprint. The
    /// composites themselves remain at their original painter positions.
    public static func planBatches(_ inputs: [Input], instances: [RenderInstance], surfaces: [Int] = [],
                                   allowBatching: Bool, maxDimension: UInt32, maxArea: UInt64,
                                   layerAt: (Int) -> LayerStep? = { _ in nil }) -> [BatchGroup] {
        guard !inputs.isEmpty else { return [] }
        var need = SIMD2<UInt32>(repeating: UInt32(step))
        func include(_ dimensions: SIMD2<UInt32>) {
            need.x = max(need.x, dimensions.x)
            need.y = max(need.y, dimensions.y)
        }
        for value in inputs { include(value.plan.size) }
        let groups = Dictionary(grouping: inputs.indices, by: { inputs[$0].target })
        let ordered = groups.values.sorted { ($0.first ?? 0) < ($1.first ?? 0) }
        var result: [BatchGroup] = []
        result.reserveCapacity(inputs.count)
        for list in ordered {
            var start = 0
            var current = single(inputs[list[0]].plan)
            var gaps: [Gap] = []
            func commit(_ end: Int) {
                include(current.totalSize)
                result.append(BatchGroup(members: Array(list[start..<end]), tiles: current.tiles, totalSize: current.totalSize))
            }
            for pos in list.indices.dropFirst() {
                let q = inputs[list[pos]]
                let r = q.plan.region
                let area = SIMD4(floorf(r.x), floorf(r.y), ceilf(r.z), ceilf(r.w))
                let eligible = allowBatching && q.batchable && inputs[list[start]].batchable &&
                    pos - start < maxBatchMembers
                if eligible {
                    gaps.append(summarize(inputs[list[pos - 1]].at, q.at, instances: instances,
                                          surfaces: surfaces, layerAt: layerAt))
                    if !gaps.contains(where: { $0.touches(area) }),
                       let packed = packBatch(list[start...pos].map { inputs[$0].plan }, frameNeed: need,
                                              maxDimension: maxDimension, maxArea: maxArea) {
                        current = packed
                        continue
                    }
                }
                commit(pos)
                start = pos
                current = single(q.plan)
                gaps.removeAll(keepingCapacity: true)
            }
            commit(list.count)
        }
        result.sort { inputs[$0.members[0]].at < inputs[$1.members[0]].at }
        return result
    }
}

/// Prepared root plans, in painter order. A nested scope has its own
/// origin and target lifetime, so it acts as a barrier for root batches.
struct BackdropBlurPacking: Sendable {
    var inputs: [BackdropBlurSchedule.Input] = []
    var groups: [BackdropBlurSchedule.BatchGroup] = []
    var size = SIMD2<UInt32>.zero

    init(_ frame: RenderFrame, maxDimension: UInt32) {
        let viewport = (UInt32(clamping: frame.width), UInt32(clamping: frame.height))
        let (cap, area) = BackdropBlurSchedule.packAreaLimit(viewport: viewport, maxDimension: maxDimension)
        guard frame.instances.count <= Int(Int32.max), frame.elementShaders.isEmpty else { return }
        var depth = 0
        for (index, item) in frame.instances.enumerated() {
            switch item.params.y {
            case KIND_LAYER: depth += 1
            case KIND_LAYER_END: depth -= 1
            case KIND_BACKDROP_BLUR where depth == 0 && item.params.x > 0:
                if let plan = BackdropBlurSchedule.planRegion(item, viewport: viewport),
                   plan.size.x <= cap, plan.size.y <= cap {
                    inputs.append(.init(at: index, plan: plan))
                }
            default: break
            }
        }
        guard !inputs.isEmpty else { return }
        groups = BackdropBlurSchedule.planBatches(inputs, instances: frame.instances,
                                                   surfaces: frame.surfaces.map { Int(clamping: $0.beforeInstance) },
                                                   allowBatching: true, maxDimension: cap, maxArea: area)
        for group in groups {
            size.x = max(size.x, group.totalSize.x)
            size.y = max(size.y, group.totalSize.y)
        }
    }
}

extension BackdropBlurPacking {
    /// A group may start with a clipped draw. The first visible member
    /// prepares the entire group's filter pyramid.
    struct Record {
        let group: BackdropBlurSchedule.BatchGroup
        let inputs: [BackdropBlurSchedule.Input]
        let size: SIMD2<UInt32>
        let position: Int

        var first: Int { inputs[group.members[0]].at }
        var plan: BackdropBlurSchedule.Plan { inputs[group.members[position]].plan }
        var tile: BackdropBlurSchedule.Tile { group.tiles[position] }

        static func single(_ plan: BackdropBlurSchedule.Plan) -> Self {
            let tile = BackdropBlurSchedule.Tile(origin: plan.origin, tileOrigin: .zero, tileSize: plan.size)
            return Self(group: .init(members: [0], tiles: [tile], totalSize: plan.size),
                        inputs: [.init(at: -1, plan: plan)], size: plan.size, position: 0)
        }
    }

    func record(at index: Int) -> Record? {
        var lo = 0, hi = groups.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2, group = groups[mid]
            if inputs[group.members[0]].at > index { hi = mid }
            else if inputs[group.members[group.members.count - 1]].at < index { lo = mid + 1 }
            else {
                guard let position = group.members.firstIndex(where: { inputs[$0].at == index }) else { return nil }
                return Record(group: group, inputs: inputs, size: size, position: position)
            }
        }
        return nil
    }
}

public enum BackdropRetentionEvent: Equatable, Sendable { case used, unused }
public enum BackdropRetentionEffect: Equatable, Sendable { case keep, release }

/// The texture may stay pooled across a short interruption. Sixty consecutive
/// prepared frames without a read return it to the allocator.
public enum BackdropRetention: Equatable, Sendable {
    public static let idleFrames: UInt32 = 60
    case active
    case idleCounting(idleFrames: UInt32)

    public init() { self = .active }
    public var idle: Int {
        if case let .idleCounting(count) = self { return Int(clamping: count) }
        return 0
    }

    @discardableResult public mutating func step(_ event: BackdropRetentionEvent) -> BackdropRetentionEffect {
        switch (self, event) {
        case (_, .used):
            self = .active
        case (.active, .unused):
            self = .idleCounting(idleFrames: 1)
        case let (.idleCounting(count), .unused):
            guard count < Self.idleFrames - 1 else {
                self = .active
                return .release
            }
            self = .idleCounting(idleFrames: count + 1)
        }
        return .keep
    }

    mutating func shouldRelease(used: Bool) -> Bool {
        step(used ? .used : .unused) == .release
    }
}

extension BackdropBlurSchedule {
    public static func batchPyramidPasses(maxLevels: Int) -> Int { min(max(0, maxLevels), mips - 1) * 2 + 1 }

    /// Equality covers placement as well as the filter kernel. An identical
    /// marker can sample another tile if a sibling changed the packing.
    struct CachedRecord: Equatable, Sendable {
        var at: Int
        var levels: Int
        var batched: Bool
        var shareBits: UInt32
        var regionBits: SIMD4<UInt32>
        var originBits: SIMD2<UInt32>
        var tileOrigin: SIMD2<UInt32>
        var tileSize: SIMD2<UInt32>

        init(_ record: BackdropBlurPacking.Record) {
            let p = record.plan, t = record.tile, r = p.region
            at = record.inputs[record.group.members[record.position]].at
            levels = p.levels
            batched = record.group.members.count > 1
            shareBits = p.share.bitPattern
            regionBits = SIMD4(r.x.bitPattern, r.y.bitPattern, r.z.bitPattern, r.w.bitPattern)
            originBits = SIMD2(t.origin.x.bitPattern, t.origin.y.bitPattern)
            tileOrigin = t.tileOrigin
            tileSize = t.tileSize
        }
    }
}

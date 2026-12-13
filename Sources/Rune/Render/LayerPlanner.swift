import Foundation
#if os(Android)
import Android
#endif

public enum LayerPoolLimits {
    #if os(WASI)
    public static let maxDimension: Int = 3072
    #else
    public static let maxDimension: Int = 4096
    #endif
    public static let spareBudgetBytes: Int = Int(LayerPolicy.spareBudget)
    public static let restingSpareBudgetBytes: Int = 8 * 1024 * 1024
}

/// A layer's scope as recorded by the planning walk (`crates/rune/src/render/layers/plan.rs`).
public struct LayerPlanScope: Sendable, Equatable {
    public var begin: UInt32
    public var end: UInt32
    public var parent: Int?
    public var edges: SIMD4<Float>
    public var vis: SIMD4<Float>
    public var clip: SIMD4<Float>
    public var limit: SIMD4<Float>
    public var fade: SIMD4<UInt32>
    public var fadeStops: SIMD2<Float>?
    public var opacity: Float
    public var blend: RenderBlend
    public var blendMode: BlendMode
    public var isolated: Bool
    public var blur: Float
    public var support: Float
    public var cache: (UInt64, UInt64)?
    public var planned: LayerPlanPlanned
    /// Rotation scopes retain the old angle/pivot API. Matrix scopes carry
    /// their complete transform so shear and perspective cannot be inlined.
    public var turn: (Float, SIMD2<Float>)?
    public var transform: RenderLayerTransform? {
        get { matrixTransform ?? turn.map { .rotation(angle: $0.0, pivot: $0.1) } }
        set {
            if case let .rotation(angle, pivot)? = newValue {
                turn = (angle, pivot)
                matrixTransform = nil
            } else {
                turn = nil
                matrixTransform = newValue
            }
        }
    }
    private var matrixTransform: RenderLayerTransform?
    public var free: Bool
    public var frame: SIMD4<Float>
    public var inlineCutout: InlineCutout = .none
    public var hole: SIMD4<Float>
    /// The layer runs a custom `El.shader` pass, so it always isolates (`Layer::shader`).
    public var shader: Bool

    public init(
        begin: UInt32,
        end: UInt32,
        parent: Int? = nil,
        edges: SIMD4<Float>,
        vis: SIMD4<Float>,
        clip: SIMD4<Float> = NO_CLIP,
        limit: SIMD4<Float> = NO_CLIP,
        fade: SIMD4<UInt32> = .zero,
        fadeStops: SIMD2<Float>? = nil,
        opacity: Float = 1.0,
        blend: RenderBlend = .sourceOver,
        blendMode: BlendMode = .normal,
        isolated: Bool = false,
        blur: Float = 0.0,
        support: Float = 0.0,
        cache: (UInt64, UInt64)? = nil,
        planned: LayerPlanPlanned = .inline,
        turn: (Float, SIMD2<Float>)? = nil,
        transform: RenderLayerTransform? = nil,
        free: Bool = false,
        frame: SIMD4<Float>? = nil,
        hole: SIMD4<Float> = .zero,
        shader: Bool = false
    ) {
        self.begin = begin
        self.end = end
        self.parent = parent
        self.edges = edges
        self.vis = vis
        self.clip = clip
        self.limit = limit
        self.fade = fade
        self.fadeStops = fadeStops
        self.opacity = opacity
        self.blend = blend
        self.blendMode = blendMode
        self.isolated = isolated
        self.blur = blur
        self.support = support
        self.cache = cache
        self.planned = planned
        self.turn = turn
        self.free = free
        self.frame = frame ?? edges
        self.hole = hole
        self.shader = shader
        if let transform { self.transform = transform }
    }

    public static func == (lhs: LayerPlanScope, rhs: LayerPlanScope) -> Bool {
        lhs.inlineCutout == rhs.inlineCutout &&
        lhs.begin == rhs.begin &&
        lhs.end == rhs.end &&
        lhs.parent == rhs.parent &&
        lhs.edges == rhs.edges &&
        lhs.vis == rhs.vis &&
        lhs.clip == rhs.clip &&
        lhs.limit == rhs.limit &&
        lhs.fade == rhs.fade && lhs.fadeStops == rhs.fadeStops &&
        lhs.opacity == rhs.opacity &&
        lhs.blend == rhs.blend &&
        lhs.blendMode == rhs.blendMode && lhs.isolated == rhs.isolated &&
        lhs.blur == rhs.blur &&
        lhs.support == rhs.support &&
        lhs.cache?.0 == rhs.cache?.0 &&
        lhs.cache?.1 == rhs.cache?.1 &&
        lhs.planned == rhs.planned &&
        lhs.transform == rhs.transform &&
        lhs.free == rhs.free &&
        lhs.frame == rhs.frame &&
        lhs.hole == rhs.hole &&
        lhs.shader == rhs.shader
    }
}

public enum LayerPlanPlanned: Sendable, Equatable {
    case hidden
    case covered
    case inline
}

public enum LayerDisposition: Sendable, Equatable {
    case skip
    case inline
    case render(rect: SIMD4<Float>, cache: (UInt64, UInt64)?)
    case cached(rect: SIMD4<Float>, cache: (UInt64, UInt64)?)

    public var rect: SIMD4<Float> {
        switch self {
        case .render(let r, _), .cached(let r, _):
            return r
        case .skip, .inline:
            return .zero
        }
    }

    public static func == (lhs: LayerDisposition, rhs: LayerDisposition) -> Bool {
        switch (lhs, rhs) {
        case (.skip, .skip), (.inline, .inline):
            return true
        case (.render(let lr, let lc), .render(let rr, let rc)):
            return lr == rr && lc?.0 == rc?.0 && lc?.1 == rc?.1
        case (.cached(let lr, let lc), .cached(let rr, let rc)):
            return lr == rr && lc?.0 == rc?.0 && lc?.1 == rc?.1
        default:
            return false
        }
    }
}

public struct LayerHeld: Sendable, Equatable {
    public var size: SIMD2<UInt32>
    public var bytes: UInt64
    public var cache: (UInt64, UInt64)?
    public var lastUsed: UInt64
    public var content: SIMD2<Float>

    public init(
        size: SIMD2<UInt32>,
        bytes: UInt64? = nil,
        cache: (UInt64, UInt64)? = nil,
        lastUsed: UInt64 = 0,
        content: SIMD2<Float> = .zero,
        bpp: UInt64 = LayerPlannerConstants.bpp
    ) {
        self.size = size
        let physical = (UInt64(size.x) * UInt64(size.y)).multipliedReportingOverflow(by: bpp)
        self.bytes = bytes ?? (physical.overflow ? UInt64.max : physical.partialValue)
        self.cache = cache
        self.lastUsed = lastUsed
        self.content = content
    }

    public static func == (lhs: LayerHeld, rhs: LayerHeld) -> Bool {
        lhs.size == rhs.size &&
        lhs.bytes == rhs.bytes &&
        lhs.cache?.0 == rhs.cache?.0 &&
        lhs.cache?.1 == rhs.cache?.1 &&
        lhs.lastUsed == rhs.lastUsed &&
        lhs.content == rhs.content
    }
}

public protocol LayerHeldDescribing {
    func held() -> LayerHeld
}

extension LayerHeld: LayerHeldDescribing {
    public func held() -> LayerHeld { self }
}

public enum LayerKept: Sendable, Equatable {
    case retained(Int)
    case spare(Int)
}

public enum LayerPoolMove: Sendable, Equatable {
    case park(Int)
    case set(slot: Int, from: LayerKept)
    case create(slot: Int, size: SIMD2<UInt32>)
    case unblur(Int)
    case drop(LayerKept)
}

/// Operations for renderers that own targets directly. A swap transfers the
/// target and any attached resources without routing them through the spare pool.
public enum LayerTargetMove: Sendable, Equatable {
    case pool(LayerPoolMove)
    case dropSlot(Int)
    case swap(Int, Int, bothHeld: Bool)
}

public enum LayerPoolSource: Sendable, Equatable {
    case slot(Int)
    case retained(Int)
    case spare(Int)
    case new(SIMD2<UInt32>)
}

public enum LayerPlannerConstants {
    public static let warmCapacity: Int = 64
    /// Layer target dimensions are rounded up to whole 64-pixel buckets (`render/layers/plan.rs::BUCKET`, `#3072`).
    public static let bucket: UInt32 = 64
    public static let bpp: UInt64 = 8
    public static let spareBytes: UInt64 = UInt64(LayerPoolLimits.spareBudgetBytes)

    private static let overLimitLogLock = NSLock()
    nonisolated(unsafe) private static var loggedOverLimitFallback = false
    nonisolated(unsafe) private static var overLimitLogSink: ((String) -> Void)? = nil

    /// Logs the over-limit inline layer fallback once per process (`render/layers/plan.rs`, `419e0c3a5`).
    internal static func logOverLimitInlineFallbackOnce(bucket: SIMD2<UInt32>, maxTarget: UInt32) {
        let sink: ((String) -> Void)?
        overLimitLogLock.lock()
        let first = !loggedOverLimitFallback
        if first { loggedOverLimitFallback = true }
        sink = overLimitLogSink
        overLimitLogLock.unlock()
        guard first else { return }
        let msg = "rune: layer target \(bucket.x)x\(bucket.y) exceeds device max_texture_dimension_2d (\(maxTarget)); drawing inline without layer isolation"
        if let sink {
            sink(msg)
        } else {
            FileHandle.standardError.write(Data("\(msg)\n".utf8))
        }
    }

    internal static func resetOverLimitFallbackLogForTesting(sink: ((String) -> Void)? = nil) {
        overLimitLogLock.lock()
        loggedOverLimitFallback = false
        overLimitLogSink = sink
        overLimitLogLock.unlock()
    }

    public static func rectOf(_ edges: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4<Float>(edges.x, edges.y, max(0.0, edges.z - edges.x), max(0.0, edges.w - edges.y))
    }

    public static func bucketOf(_ bounds: SIMD4<Float>) -> (bucket: SIMD2<UInt32>, width: UInt32, height: UInt32) {
        // A huge world-space cache can be clipped to a small visible layer. Saturate
        // at the largest representable 64-pixel bucket until the planner clips it.
        let largestBucket = Double(UInt32.max - (Self.bucket - 1))
        let w = UInt32(min(Double(max(0, bounds.z)), largestBucket))
        let h = UInt32(min(Double(max(0, bounds.w)), largestBucket))
        let bw = ((w + (Self.bucket - 1)) / Self.bucket) * Self.bucket
        let bh = ((h + (Self.bucket - 1)) / Self.bucket) * Self.bucket
        return (SIMD2<UInt32>(bw, bh), w, h)
    }

    /// A valid isolated layer can end at a device limit which falls inside
    /// the last 64-pixel bucket. Only the backing allocation is rounded.
    static func clampedBucketOf(_ bounds: SIMD4<Float>, maxTarget: UInt32)
        -> (bucket: SIMD2<UInt32>, width: UInt32, height: UInt32) {
        let size = bucketOf(bounds)
        return ([min(size.bucket.x, maxTarget), min(size.bucket.y, maxTarget)], size.width, size.height)
    }

    /// Whether a target of `size` fits a layer drawing `width`×`height` (`bucket`), used alike
    /// when keeping a slot's target, handing one to a later layer, and claiming a parked spare
    /// (`render/layers/plan.rs::size_fits`, `#3072`).
    public static func sizeFits(
        size: SIMD2<UInt32>,
        width: UInt32,
        height: UInt32,
        bucket: SIMD2<UInt32>
    ) -> Bool {
        guard size.x >= width, size.y >= height else { return false }
        let area = UInt64(max(width, Self.bucket)) * UInt64(max(height, Self.bucket))
        return size == bucket || area > UInt64.max / 2 || UInt64(size.x) * UInt64(size.y) <= 2 * area
    }

    /// Hides the layers `open` still holds when a frame's instances end, and every layer opened after
    /// the first of them (all inside it): a layer never closed draws nothing, its scope running to
    /// the frame's last instance (`render/layers/plan.rs::hide_unclosed`, commit `b5d991dda`).
    public static func hideUnclosed(
        plan: inout [LayerPlanScope],
        open: inout [Int],
        instanceCount: Int
    ) {
        guard let first = open.first else { return }
        let last = UInt32(max(0, instanceCount - 1))
        for at in open {
            if at < plan.count {
                plan[at].end = last
            }
        }
        if first < plan.count {
            for idx in first..<plan.count {
                plan[idx].planned = .hidden
            }
        }
        open.removeAll(keepingCapacity: true)
    }
}

public struct LayerPoolSnapshot<T: LayerHeldDescribing> {
    public var slots: [T?]
    public var retained: [T]
    public var spare: [T]
    public var bpp: UInt64

    public init(slots: [T?] = [], retained: [T] = [], spare: [T] = [], bpp: UInt64 = LayerPlannerConstants.bpp) {
        self.bpp = max(1, bpp)
        self.slots = slots
        self.retained = retained
        self.spare = spare
    }

    func held(_ source: LayerPoolSource) -> LayerHeld {
        switch source {
        case .slot(let index):
            return slots[index]!.held()
        case .retained(let at):
            return retained[at].held()
        case .spare(let at):
            return spare[at].held()
        case .new(let size):
            return LayerHeld(size: size, bpp: bpp)
        }
    }
}

public struct LayerPoolView: @unchecked Sendable {
    public enum OwnerKind: Sendable, Equatable {
        case retained
        case spare
    }

    public let ownerKind: OwnerKind
    public var len: Int = 0
    public var moved: Bool = false
    public var order: [LayerPoolSource] = []
    public var visits: UInt64 = 0

    public init(ownerKind: OwnerKind) {
        self.ownerKind = ownerKind
    }

    private func own(_ index: Int) -> LayerPoolSource {
        switch ownerKind {
        case .retained: return .retained(index)
        case .spare: return .spare(index)
        }
    }

    public mutating func reset(_ len: Int) {
        self.len = len
        self.moved = false
        self.order.removeAll(keepingCapacity: true)
    }

    public func source(_ place: Int) -> LayerPoolSource {
        moved ? order[place] : own(place)
    }

    mutating func held<T: LayerHeldDescribing>(_ place: Int, pools: LayerPoolSnapshot<T>) -> LayerHeld {
        visits &+= 1
        return pools.held(source(place))
    }

    mutating func position<T: LayerHeldDescribing>(pools: LayerPoolSnapshot<T>, _ test: (LayerHeld) -> Bool) -> Int? {
        for place in 0..<len {
            if test(held(place, pools: pools)) {
                return place
            }
        }
        return nil
    }

    mutating func bytes<T: LayerHeldDescribing>(pools: LayerPoolSnapshot<T>) -> UInt64 {
        var total: UInt64 = 0
        for place in 0..<len {
            let addition = total.addingReportingOverflow(held(place, pools: pools).bytes)
            total = addition.overflow ? .max : addition.partialValue
        }
        return total
    }

    mutating func oldest<T: LayerHeldDescribing>(pools: LayerPoolSnapshot<T>) -> Int {
        var bestPlace = 0
        var bestUsed = held(0, pools: pools).lastUsed
        for place in 1..<len {
            let used = held(place, pools: pools).lastUsed
            if used < bestUsed {
                bestUsed = used
                bestPlace = place
            }
        }
        return bestPlace
    }

    public mutating func ownOrder() {
        if moved { return }
        visits &+= UInt64(len)
        order.reserveCapacity(max(order.capacity, len))
        order.removeAll(keepingCapacity: true)
        for i in 0..<len {
            order.append(own(i))
        }
        moved = true
    }

    @discardableResult
    public mutating func swapRemove(_ place: Int) -> LayerPoolSource {
        ownOrder()
        len -= 1
        let removed = order[place]
        if place < order.count - 1 {
            order[place] = order[order.count - 1]
        }
        order.removeLast()
        return removed
    }

    public mutating func push(_ source: LayerPoolSource) {
        ownOrder()
        len += 1
        order.append(source)
    }
}

private func shrinkScratch<T>(_ scratch: inout [T], keep: Int, trigger: Int) {
    if scratch.capacity > trigger {
        var shrunk: [T] = []
        shrunk.reserveCapacity(keep)
        shrunk.append(contentsOf: scratch)
        scratch = shrunk
    }
}

public struct LayerPlanner: @unchecked Sendable {
    public var dispositions: [LayerDisposition] = []
    public private(set) var targetMoves: [LayerTargetMove] = []
    private var initialSpares = 0

    /// Preserve the original exhaustive switch API for external pool owners.
    /// Production renderers consume targetMoves directly. Only callers using
    /// the older operations need to expand a swap into adjacent park/set pairs.
    public var moves: [LayerPoolMove] {
        get {
            var spare = initialSpares
            var result: [LayerPoolMove] = []
            result.reserveCapacity(targetMoves.count)
            for action in targetMoves {
                switch action {
                case .pool(let move):
                    switch move {
                    case .park: spare += 1
                    case .set(_, .spare), .drop(.spare): spare -= 1
                    default: break
                    }
                    result.append(move)
                case .dropSlot(let slot):
                    result.append(.park(slot))
                    result.append(.drop(.spare(spare)))
                case .swap(let first, let later, let bothHeld):
                    result.append(.park(first))
                    if bothHeld {
                        result.append(.park(later))
                        result.append(.set(slot: first, from: .spare(spare + 1)))
                    }
                    result.append(.set(slot: later, from: .spare(spare)))
                }
            }
            return result
        }
        set { targetMoves = newValue.map(LayerTargetMove.pool) }
    }
    public var slots: [LayerPoolSource?] = []
    public var kept: LayerPoolView = LayerPoolView(ownerKind: .retained)
    public var parked: LayerPoolView = LayerPoolView(ownerKind: .spare)
    public var settles: UInt64 = 0

    public init() {}

    public func capacities() -> [Int] {
        [
            dispositions.capacity,
            targetMoves.capacity,
            slots.capacity,
            kept.order.capacity,
            parked.order.capacity,
        ]
    }

    public mutating func decide<T: LayerHeldDescribing>(
        plan: [LayerPlanScope],
        pools: LayerPoolSnapshot<T>,
        budget: UInt64,
        isolate: Bool,
        maxDim: UInt32,
        maxTarget: UInt32 = .max,
        maxCaches: Int = MAX_RETAINED_TARGETS,
        // Direct clients can supply synthetic scopes whose actual contents
        // live outside the draw stream. The native paint walk always has
        // exact marker ranges and must never cache a missing elided raster.
        rangesIncludeContents: Bool = false
    ) {
        let bpp = max(1, pools.bpp)
        dispositions.removeAll(keepingCapacity: true)
        dispositions.reserveCapacity(plan.count)
        for _ in 0..<plan.count { dispositions.append(.skip) }
        slots.removeAll(keepingCapacity: true)
        let slotCount = max(pools.slots.count, plan.count)
        slots.reserveCapacity(slotCount)
        for index in 0..<slotCount {
            if index < pools.slots.count, pools.slots[index] != nil {
                slots.append(.slot(index))
            } else {
                slots.append(nil)
            }
        }
        targetMoves.removeAll(keepingCapacity: true)
        kept.reset(pools.retained.count)
        initialSpares = pools.spare.count
        parked.reset(initialSpares)

        // A blend child samples the direct parent's transparent backing,
        // even when that parent is an opaque, integer-aligned clip.
        var blendParents = Set<Int>()
        var overflowed = Set<Int>()
        for layer in plan where !layer.blendMode.isNormal && layer.planned != .hidden {
            if let parent = layer.parent, layer.edges.z > layer.edges.x, layer.edges.w > layer.edges.y {
                blendParents.insert(parent)
            }
        }

        var active: UInt64 = 0
        var activeCount = 0
        // Claim resident cache hits first so existing on-screen caches never thrash under a tight budget.
        for (index, layer) in plan.enumerated() {
            let rect = LayerPlannerConstants.rectOf(layer.edges)
            if rect.z == 0 || rect.w == 0 || !isolate || layer.planned != .inline { continue }
            guard let cache = layer.cache else { continue }
            guard let at = kept.position(pools: pools, { $0.cache?.0 == cache.0 && $0.cache?.1 == cache.1 }) else { continue }
            let bytes = kept.held(at, pools: pools).bytes
            let over = bytes > budget - active || activeCount >= maxCaches
            if over && layer.end > layer.begin && layer.end - layer.begin > 1 { continue }
            if !over { active += bytes; activeCount += 1 }
            dispositions[index] = .cached(rect: rect, cache: over ? nil : cache)
            slots[index] = kept.swapRemove(at)
            targetMoves.append(.pool(.set(slot: index, from: .retained(at))))
        }

        for (index, layer) in plan.enumerated() {
            let parentOverflowed = !layer.blendMode.isNormal && layer.parent.map(overflowed.contains) == true
            if !parentOverflowed, case .cached = dispositions[index] { continue }
            let rect = LayerPlannerConstants.rectOf(layer.edges)
            let parentDisp = layer.parent.map { dispositions[$0] }
            let parentBlocked: Bool = switch parentDisp {
            case .some(.skip), .some(.cached): true
            default: false
            }
            if layer.planned == .hidden || rect.z == 0 || rect.w == 0 || parentBlocked || parentOverflowed {
                dispositions[index] = .skip
                if !rangesIncludeContents { parkSlot(index, pools: pools) }
                continue
            }
            if !isolate {
                dispositions[index] = .inline
                if !rangesIncludeContents { parkSlot(index, pools: pools) }
                continue
            }

            var bounds = rect
            var b = LayerPlannerConstants.bucketOf(bounds)
            var cache: (UInt64, UInt64)? = nil
            if let reqCache = layer.cache {
                let previous = kept.position(pools: pools, { $0.cache?.0 == reqCache.0 })
                let pixels = UInt64(b.bucket.x) * UInt64(b.bucket.y)
                let hasContents = layer.end > layer.begin && layer.end - layer.begin > 1
                if !rangesIncludeContents || hasContents,
                   b.bucket.x <= maxDim && b.bucket.y <= maxDim && pixels <= (budget - active) / bpp,
                   activeCount < maxCaches {
                    activeCount += 1
                    active += pixels * bpp
                    cache = reqCache
                    if let at = previous {
                        parkSlot(index, pools: pools)
                        slots[index] = kept.swapRemove(at)
                        targetMoves.append(.pool(.set(slot: index, from: .retained(at))))
                    } else {
                        trim(active: active, budget: budget, count: max(0, maxCaches) - activeCount, pools: pools)
                    }
                } else {
                    if let at = previous {
                        kept.swapRemove(at)
                        targetMoves.append(.pool(.drop(.retained(at))))
                    }
                    bounds = LayerPlannerConstants.rectOf(layer.vis)
                    b = LayerPlannerConstants.bucketOf(bounds)
                }
            }

            let additiveParent = layer.parent.map { plan[$0].blend == .plusLighter } ?? false
            let scissorClip = layer.clip == NO_CLIP || (
                layer.fade == .zero &&
                abs(layer.clip.x - round(layer.clip.x)) < 1e-3 &&
                abs(layer.clip.y - round(layer.clip.y)) < 1e-3 &&
                abs(layer.clip.z - round(layer.clip.z)) < 1e-3 &&
                abs(layer.clip.w - round(layer.clip.w)) < 1e-3
            )
            if cache == nil &&
                !layer.shader && !layer.isolated && !blendParents.contains(index) &&
                layer.opacity == 1.0 &&
                layer.blend == .sourceOver && layer.blendMode == .normal &&
                !additiveParent &&
                layer.blur == 0.0 &&
                layer.fade.w == 0 && layer.fadeStops == nil &&
                scissorClip &&
                layer.transform == nil &&
                layer.hole.w == 0.0
            {
                dispositions[index] = .inline
                if !rangesIncludeContents { parkSlot(index, pools: pools) }
                continue
            }

            if cache == nil && (b.width > maxTarget || b.height > maxTarget) {
                let visible = LayerPlannerConstants.rectOf(layer.vis)
                let clipped = LayerPlannerConstants.bucketOf(visible)
                if clipped.width > 0, clipped.height > 0, clipped.width <= maxTarget, clipped.height <= maxTarget {
                    bounds = visible
                    b = clipped
                }
            }
            if b.width == 0 || b.height == 0 {
                dispositions[index] = .skip
                if !rangesIncludeContents { parkSlot(index, pools: pools) }
                continue
            }
            if b.width > maxTarget || b.height > maxTarget {
                // Do not let the blend child use the opaque ancestor as its destination.
                if blendParents.contains(index) { overflowed.insert(index) }
                // No texture that size can be made: drawn unisolated beats failing the frame (`b5d991dda`, `419e0c3a5`).
                LayerPlannerConstants.logOverLimitInlineFallbackOnce(bucket: [b.width, b.height], maxTarget: maxTarget)
                dispositions[index] = .inline
                if !rangesIncludeContents { parkSlot(index, pools: pools) }
                continue
            }

            dispositions[index] = .render(rect: bounds, cache: cache)
            if !rangesIncludeContents {
                assignTarget(index, bounds: bounds, plan: plan, pools: pools, maxTarget: maxTarget, allowHandoff: false)
            }
        }
        trim(active: active, budget: budget, count: max(0, maxCaches) - activeCount, pools: pools)
        guard rangesIncludeContents else { return }

        // With exact marker ranges every disposition is known. A displaced
        // texture can move to a later slot, including across a chain of swaps,
        // before we allocate anything for the earlier slot.
        for index in plan.indices {
            switch dispositions[index] {
            case .cached: continue
            case .skip, .inline: parkSlot(index, pools: pools)
            case .render(let bounds, _):
                assignTarget(index, bounds: bounds, plan: plan, pools: pools, maxTarget: maxTarget, allowHandoff: true)
            }
        }
    }

    private func laterTaker<T: LayerHeldDescribing>(
        after index: Int, size: SIMD2<UInt32>, maxTarget: UInt32, pools: LayerPoolSnapshot<T>
    ) -> Int? {
        for next in (index + 1)..<dispositions.count {
            guard case .render(let bounds, _) = dispositions[next] else { continue }
            let b = LayerPlannerConstants.clampedBucketOf(bounds, maxTarget: maxTarget)
            guard LayerPlannerConstants.sizeFits(size: size, width: b.width, height: b.height, bucket: b.bucket)
            else { continue }
            if let source = slots[next],
               LayerPlannerConstants.sizeFits(size: pools.held(source).size, width: b.width,
                                              height: b.height, bucket: b.bucket) { continue }
            return next
        }
        return nil
    }

    private mutating func assignTarget<T: LayerHeldDescribing>(
        _ index: Int, bounds: SIMD4<Float>, plan: [LayerPlanScope],
        pools: LayerPoolSnapshot<T>, maxTarget: UInt32, allowHandoff: Bool
    ) {
        let b = LayerPlannerConstants.clampedBucketOf(bounds, maxTarget: maxTarget)
        while let source = slots[index] {
            let size = pools.held(source).size
            if LayerPlannerConstants.sizeFits(size: size, width: b.width, height: b.height, bucket: b.bucket) {
                break
            }
            if !allowHandoff {
                parkSlot(index, pools: pools)
                break
            }
            guard let later = laterTaker(after: index, size: size, maxTarget: maxTarget, pools: pools) else {
                slots[index] = nil
                targetMoves.append(.dropSlot(index))
                break
            }
            targetMoves.append(.swap(index, later, bothHeld: slots[later] != nil))
            slots.swapAt(index, later)
            if plan[later].blur == 0 { targetMoves.append(.pool(.unblur(later))) }
        }
        if slots[index] == nil {
            let spareAt = parked.position(pools: pools) { t in
                LayerPlannerConstants.sizeFits(size: t.size, width: b.width, height: b.height, bucket: b.bucket)
            }
            if let at = spareAt {
                slots[index] = parked.swapRemove(at)
                targetMoves.append(.pool(.set(slot: index, from: .spare(at))))
            } else {
                slots[index] = .new(b.bucket)
                targetMoves.append(.pool(.create(slot: index, size: b.bucket)))
            }
        }
        if plan[index].blur == 0 { targetMoves.append(.pool(.unblur(index))) }
    }

    public mutating func settle(len: Int, retained: Int, spare: Int) {
        settles &+= 1
        targetMoves.removeAll(keepingCapacity: true)
        slots.removeAll(keepingCapacity: true)
        kept.reset(0)
        parked.reset(0)
        if len == 0 {
            dispositions.removeAll(keepingCapacity: true)
        }
        // Reserve 32 when small so Swift's malloc_good_size rounding keeps Array.capacity <= 64 (warmCapacity).
        let smallReserve = LayerPlannerConstants.warmCapacity / 2
        let trigger = max(len, LayerPlannerConstants.warmCapacity) * 2
        let keep = len <= smallReserve ? smallReserve : max(len, LayerPlannerConstants.warmCapacity)
        shrinkScratch(&dispositions, keep: keep, trigger: trigger)
        shrinkScratch(&targetMoves, keep: keep, trigger: trigger)
        shrinkScratch(&slots, keep: keep, trigger: trigger)
        let keptKeep = retained <= smallReserve ? smallReserve : max(retained, LayerPlannerConstants.warmCapacity)
        let keptTrigger = max(retained, LayerPlannerConstants.warmCapacity) * 2
        shrinkScratch(&kept.order, keep: keptKeep, trigger: keptTrigger)
        let parkedKeep = spare <= smallReserve ? smallReserve : max(spare, LayerPlannerConstants.warmCapacity)
        let parkedTrigger = max(spare, LayerPlannerConstants.warmCapacity) * 2
        shrinkScratch(&parked.order, keep: parkedKeep, trigger: parkedTrigger)
    }

    private mutating func parkSlot<T: LayerHeldDescribing>(_ index: Int, pools: LayerPoolSnapshot<T>) {
        guard index < slots.count, let source = slots[index] else { return }
        slots[index] = nil
        let cap = LayerPolicy.spareBytes(bpp: pools.bpp)
        if pools.held(source).bytes > cap {
            // A single oversize slot cannot displace older useful spares.
            targetMoves.append(.dropSlot(index))
            return
        }
        targetMoves.append(.pool(.park(index)))
        parked.push(source)
        var totalBytes = parked.bytes(pools: pools)
        while totalBytes > cap || parked.len > MAX_SPARE_TARGETS {
            let oldest = parked.oldest(pools: pools)
            totalBytes -= parked.held(oldest, pools: pools).bytes
            parked.swapRemove(oldest)
            targetMoves.append(.pool(.drop(.spare(oldest))))
        }
    }

    private mutating func trim<T: LayerHeldDescribing>(active: UInt64, budget: UInt64, count: Int, pools: LayerPoolSnapshot<T>) {
        let available = budget >= active ? (budget - active) : 0
        var totalBytes = kept.bytes(pools: pools)
        while totalBytes > available || kept.len > count {
            let oldest = kept.oldest(pools: pools)
            totalBytes -= kept.held(oldest, pools: pools).bytes
            kept.swapRemove(oldest)
            targetMoves.append(.pool(.drop(.retained(oldest))))
        }
    }
}

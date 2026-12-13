import Foundation

/// Safety of replaying a changed rectangle over a retained color target.
/// The two relevant regions of a backdrop are the composited quad and
/// the larger region from which the filter reads. Content drawn *after*
/// the filter can change in that halo without invalidating the snapshot.
struct DamageHazards: Sendable {
    typealias Size = DamageCull.Size
    typealias Edges = DamageCull.Edges
    typealias Signature = SIMD2<UInt64>

    struct Blur: Sendable, Equatable {
        var at: Int
        var rect: Edges
        var bounds: Edges
        var words: [UInt32]
        var region: SIMD4<UInt32>
        var hasFade: Bool
        var root: Bool
        var enclosing: Signature?
        var prepared: Bool
        var cache: BackdropBlurSchedule.CachedRecord?

        static func == (a: Self, b: Self) -> Bool {
            a.rect == b.rect && a.bounds == b.bounds && a.words == b.words &&
            a.region == b.region && a.hasFade == b.hasFade && a.root == b.root &&
            a.enclosing == b.enclosing && a.prepared == b.prepared
        }
    }

    struct Layer: Sendable, Equatable {
        var local: Edges
        var screen: Edges
        var enclosing: Signature?
        var free: Bool
        var fade: SIMD4<UInt32>
        var count: Int
        var content: Signature
        var envelope: Signature
        var partialMode: LayerPartialMode
        var cached: Bool

        func sameEnvelopeAndEffect(_ other: Self) -> Bool {
            local == other.local && screen == other.screen && enclosing == other.enclosing &&
                free == other.free && fade == other.fade && envelope == other.envelope &&
                partialMode == other.partialMode
        }
    }

    private struct OpenScope {
        var begin: Int
        var bounds: SIMD4<Float>
        var transform: RenderLayerTransform?
        var blur: Float
        var free: Bool
        var signature: Signature
        var mode: LayerPartialMode?
        var reach: SIMD4<Float>
        var nonPointwise: Bool
    }

    private(set) var blurs: [Blur] = []
    private(set) var layers: [Layer] = []
    private(set) var scopes: [ClosedRange<Int>] = []
    private(set) var blocked: String?
    private(set) var srgb = false
    private(set) var fade = SIMD2<UInt32>.zero
    private(set) var size: Size = (0, 0)

    var storageBytes: Int {
        var result = DamageMemory.bytes(blurs) + DamageMemory.bytes(layers) + DamageMemory.bytes(scopes)
        for blur in blurs { result += DamageMemory.bytes(blur.words) }
        return result
    }

    mutating func trimUnused() {
        DamageMemory.trim(&blurs, floor: 16)
        DamageMemory.trim(&layers, floor: 16)
        DamageMemory.trim(&scopes, floor: 16)
    }

    private static func bits(_ x: Float) -> UInt32 { x == 0 ? 0 : x.bitPattern }

    private static func rotate(_ x: UInt64, _ count: Int) -> UInt64 {
        x << count | x >> (64 - count)
    }

    static func mix(_ hash: inout Signature, words: UnsafeBufferPointer<UInt32>) {
        var a = hash.x, b = hash.y
        for word in words {
            let w = UInt64(word)
            a = (a ^ w) &* 0x0100_0000_01b3
            b = rotate(b &+ w &* 0xbf58_476d_1ce4_e5b9, 27) &* 0x94d0_49bb_1331_11eb
        }
        hash = Signature(a, b)
    }

    /// Hash the complete closed scope, including both markers, packed
    /// clip lanes, signed zero and NaN payloads. Match the raw GPU ABI.
    static func hashInstances(_ slice: ArraySlice<RenderInstance>) -> Signature {
        let n = UInt64(slice.count)
        var h = Signature(0xcbf2_9ce4_8422_2325 ^ n, 0x9e37_79b9_7f4a_7c15 ^ rotate(n, 32))
        slice.withUnsafeBytes { mix(&h, words: $0.bindMemory(to: UInt32.self)) }
        let a = (h.x ^ (h.x >> 30)) &* 0xbf58_476d_1ce4_e5b9
        let b = (h.y ^ (h.y >> 31)) &* 0x94d0_49bb_1331_11eb
        return Signature(a ^ (a >> 27), b ^ (b >> 29))
    }

    static func commonPrefix(_ previous: [RenderInstance], _ current: [RenderInstance], through end: Int) -> Int {
        let count = max(0, min(previous.count, current.count, end))
        return previous.withUnsafeBytes { a in
            current.withUnsafeBytes { b in
                if count == 0 || a.baseAddress == b.baseAddress { return count }
                var i = 0
                while i + InstanceBytes.block <= count,
                      InstanceBytes.same(a, b, i, InstanceBytes.block) { i += InstanceBytes.block }
                while i < count && InstanceBytes.same(a, b, i) { i += 1 }
                return i
            }
        }
    }

    private static func union(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
        if a.z <= a.x || a.w <= a.y { return b }
        if b.z <= b.x || b.w <= b.y { return a }
        return SIMD4(min(a.x, b.x), min(a.y, b.y), max(a.z, b.z), max(a.w, b.w))
    }

    private static func project(_ bounds: SIMD4<Float>, stack: [OpenScope]) -> SIMD4<Float>? {
        guard FrameDamage.finite(bounds) else { return nil }
        if bounds.z <= bounds.x || bounds.w <= bounds.y { return .zero }
        var r = bounds
        for scope in stack.reversed() {
            let pad = ceilf(3 * scope.blur)
            r += SIMD4(-pad - scope.reach.x, -pad - scope.reach.y, pad + scope.reach.z, pad + scope.reach.w)
            if let transform = scope.transform {
                guard let next = transform.bounds(r) else { return nil }
                r = next
            }
            guard FrameDamage.finite(r) else { return nil }
        }
        return r
    }

    init(frame: RenderFrame, packing: BackdropBlurPacking?, unchangedEffects: Bool = false,
         verifiedSurfaces: Bool = false, shaderStatus: ((UInt64) -> ShaderStatus)? = nil) {
        let items = frame.instances
        size = (UInt32(clamping: frame.width), UInt32(clamping: frame.height))
        srgb = frame.srgbBlend
        fade = SIMD2(Self.bits(frame.fadeStops.x), Self.bits(frame.fadeStops.y))
        guard verifiedSurfaces || frame.surfaces.isEmpty else { blocked = "surface"; return }
        guard let effects = Self.layerEffects(frame, shaderStatus: shaderStatus) else {
            blocked = "layer"
            return
        }
        var stack: [OpenScope] = []
        for (index, item) in items.enumerated() {
            let r = item.rect
            switch item.primitiveKind {
            case .effect:
                if !unchangedEffects || item.params.x != 0 { blocked = "effect"; return }
            case .layer:
                let effect = effects[index]
                guard item.params.w == 0 || item.params.w == 1 || item.isAffineLayer || item.isPerspectiveLayer ||
                      item.layerFadeStops != nil || effect != nil,
                      FrameDamage.finite(r), FrameDamage.finite(item.clip), FrameDamage.finite(item.params),
                      item.fill.w.isFinite, item.border.y.isFinite else { blocked = "layer"; return }
                let transform = item.layerTransform
                let free = transform != nil || stack.last?.free == true
                var h = stack.last?.signature ?? Signature(0xcbf2_9ce4_8422_2325, 0x9e37_79b9_7f4a_7c15)
                withUnsafeBytes(of: item) { Self.mix(&h, words: $0.bindMemory(to: UInt32.self)) }
                if let effect {
                    withUnsafeBytes(of: effect.signature) { Self.mix(&h, words: $0.bindMemory(to: UInt32.self)) }
                }
                let blur = layerBlurSigma(item.params.z)
                let constrained = stack.last?.nonPointwise == true || free || blur > 0
                let mode: LayerPartialMode?
                if constrained && (free || blur > 0 || effect != nil || item.layerFadeStops != nil) {
                    mode = .disjointOnly
                } else {
                    mode = effect?.mode ?? (item.layerFadeStops == nil ? nil : .pointwise)
                }
                stack.append(OpenScope(begin: index, bounds: SIMD4(r.x, r.y, r.x + r.z, r.y + r.w),
                                       transform: transform, blur: blur, free: free, signature: h,
                                       mode: mode, reach: effect?.reach ?? .zero,
                                       nonPointwise: constrained || mode == .disjointOnly || mode == .selfContained))
            case .layerEnd:
                guard let scope = stack.popLast() else { blocked = "layer"; return }
                let begin = items[scope.begin], b = scope.bounds
                let pad = ceilf(3 * scope.blur)
                let local = b + SIMD4(-pad - scope.reach.x, -pad - scope.reach.y,
                                      pad + scope.reach.z, pad + scope.reach.w)
                var parent = local
                if let transform = scope.transform {
                    guard let next = transform.bounds(parent) else { blocked = "layer"; return }
                    parent = next
                }
                if let mode = scope.mode {
                    guard let screen = Self.project(parent, stack: stack),
                          let a = DamageCull.paddedEdges(local, pad: 1, size: size),
                          let b = DamageCull.paddedEdges(screen, pad: 1, size: size) else {
                        blocked = "layer"
                        return
                    }
                    let range = scope.begin...index
                    scopes.append(range)
                    layers.append(Layer(local: a, screen: b, enclosing: stack.last?.signature, free: scope.free,
                                        fade: begin.fade, count: range.count, content: Self.hashInstances(items[range]),
                                        envelope: scope.signature, partialMode: mode, cached: begin.params.w == 1))
                }
                if !stack.isEmpty {
                    let i = stack.count - 1
                    stack[i].bounds = Self.union(stack[i].bounds, parent)
                }
            case .backdropBlur:
                guard FrameDamage.finite(r), FrameDamage.finite(item.clip),
                      item.params.x >= 0, item.params.x.isFinite else { blocked = "backdrop blur"; return }
                guard let plan = BackdropBlurSchedule.planRegion(item, viewport: size) else { continue }
                let clip = item.clip
                let rect = SIMD4(max(r.x, clip.x), max(r.y, clip.y),
                                 min(r.x + r.z, clip.z), min(r.y + r.w, clip.w))
                guard var quad = DamageCull.paddedEdges(rect, pad: 1, size: size),
                      var halo = DamageCull.paddedEdges(plan.region, pad: 1, size: size) else {
                    blocked = "backdrop blur"
                    return
                }
                halo = DamageCull.union(halo, DamageCull.effectBounds(item, size: size))
                if !stack.isEmpty {
                    guard let projected = Self.project(rect, stack: stack),
                          let footprint = Self.project(plan.region, stack: stack),
                          let q = DamageCull.paddedEdges(projected, pad: 1, size: size),
                          let h = DamageCull.paddedEdges(footprint, pad: 1, size: size) else {
                        blocked = "backdrop blur"
                        return
                    }
                    quad = DamageCull.union(quad, q)
                    halo = DamageCull.union(halo, h)
                    let i = stack.count - 1
                    stack[i].bounds = Self.union(stack[i].bounds, rect)
                }
                let p = plan.region
                let root = stack.isEmpty
                let record = root ? packing?.record(at: index) : nil
                let eligible = packing?.groups.count == 1 && root
                blurs.append(Blur(at: index, rect: quad, bounds: halo,
                                  words: withUnsafeBytes(of: item) { Array($0.bindMemory(to: UInt32.self)) },
                                  region: SIMD4(Self.bits(p.x), Self.bits(p.y), Self.bits(p.z), Self.bits(p.w)),
                                  hasFade: item.fade != .zero, root: root, enclosing: stack.last?.signature,
                                  prepared: record != nil, cache: eligible ? record.map(BackdropBlurSchedule.CachedRecord.init) : nil))
            default:
                if !stack.isEmpty {
                    let i = stack.count - 1, bounds = item.layerBoundsNonScope()
                    guard FrameDamage.finite(bounds) else { blocked = "layer"; return }
                    stack[i].bounds = Self.union(stack[i].bounds, bounds)
                }
            }
        }
        if !stack.isEmpty { blocked = "layer" }
    }

    func checkSlots(_ slots: [UInt32], current: [RenderInstance], previous: [RenderInstance]?) -> String? {
        if let blocked { return blocked }
        for slot in slots {
            let i = Int(clamping: slot)
            for item in [current.indices.contains(i) ? current[i] : nil,
                         previous.flatMap({ $0.indices.contains(i) ? $0[i] : nil })].compactMap({ $0 }) {
                if item.primitiveKind == .backdropBlur { return "backdrop blur" }
                if item.primitiveKind == .layer && !FrameDamage.layerInPlace(item) { return "layer" }
            }
            if scopes.contains(where: { $0.contains(i) }) { return "layer" }
        }
        return nil
    }

    func rejection(previous: Self?, rects: [Edges], firstChanged: Int?, cachedBefore: Int = 0,
                   allowSeedHalo: Bool = false, destinationReadable: Bool = true,
                   allowLayerRedraw: Bool = true) -> String? {
        if let blocked { return blocked }
        let sameFade = previous == nil || previous?.fade == fade
        if let previous {
            if previous.blocked != nil { return previous.blocked }
            if blurs != previous.blurs { return "backdrop blur" }
            if previous.srgb != srgb || size != previous.size {
                if !blurs.isEmpty { return "backdrop blur" }
                if !layers.isEmpty || !previous.layers.isEmpty { return "layer" }
            }
        }
        for (i, blur) in blurs.enumerated() {
            if blur.root && !destinationReadable || !sameFade && blur.hasFade { return "backdrop blur" }
            let touches = rects.contains { DamageCull.intersects($0, blur.rect) }
            guard touches || rects.contains(where: { DamageCull.intersects($0, blur.bounds) }) else { continue }
            if let previous {
                let old = previous.blurs[i]
                guard sameFade, old.at == blur.at, let firstChanged, firstChanged > blur.at else { return "backdrop blur" }
                if touches && (blur.at >= cachedBefore || blur.cache == nil || blur.cache != old.cache) {
                    return "backdrop blur"
                }
            } else if !allowSeedHalo || (touches && blur.cache == nil) {
                return "backdrop blur"
            }
        }
        if !sameFade && (layers.contains { $0.fade != .zero } || previous?.layers.contains { $0.fade != .zero } == true) {
            return "layer"
        }
        guard Self.layersCanReplay(previous: previous?.layers, current: layers, rects: rects,
                                   allowLayerRedraw: allowLayerRedraw) else { return "layer" }
        return nil
    }
}

extension DamageHazards {
    /// Retained redrawing consumes flat runs and individual cached blurs.
    /// Conservatively touching axes can include a marker just beyond the
    /// scissor. In that case omit it instead of issuing an unnecessary pass.
    func separatingBlurs(_ cull: SharedDamageRuns, rects: [Edges]) -> (SharedDamageRuns, Bool) {
        guard !blurs.isEmpty else { return (cull, false) }
        var output: [[Range<Int>]] = []
        var samples = false
        var clips = cull.inlineClips
        for (row, rect) in zip(cull.runs, rects) {
            var ranges: [Range<Int>] = []
            var index = 0
            for run in row {
                let begin = ranges.count
                var start = run.lowerBound
                while index < blurs.count, blurs[index].at < run.upperBound {
                    let blur = blurs[index]
                    index += 1
                    guard blur.at >= start else { continue }
                    if start < blur.at { ranges.append(start..<blur.at) }
                    if DamageCull.intersects(rect, blur.rect) {
                        ranges.append(blur.at..<(blur.at + 1))
                        samples = true
                    }
                    start = blur.at + 1
                }
                if start < run.upperBound { ranges.append(start..<run.upperBound) }
                if let clip = cull.inlineClips[run.lowerBound] {
                    for part in ranges[begin...] { clips[part.lowerBound] = clip }
                }
            }
            output.append(ranges)
        }
        return (SharedDamageRuns(runs: output, layersReached: cull.layersReached, inlineClips: clips), samples)
    }
}

struct BackdropReplay: Sendable {
    var packing: BackdropBlurPacking
    var epoch: UInt64
}

/// Explicit compositor and loop draws have no automatic upload receipt.
/// Keep only the instance prefix that produces the last backdrop. An image
/// or glyph atlas edit can change that prefix without changing any instance.
struct ArmedDamageHistory: Sendable {
    private(set) var hazards: DamageHazards
    private var prefix: [RenderInstance]
    private let images: [UInt64]
    private let glyphs: [UInt64]
    private let textEmitKey: UInt64?
    private let untrackedAtlas: Bool
    private var epoch: UInt64 = 0
    private var dirtyFrom = 0

    init(_ frame: RenderFrame, packing: BackdropBlurPacking?, unchangedEffects: Bool,
         shaderStatus: ((UInt64) -> ShaderStatus)? = nil) {
        hazards = DamageHazards(frame: frame, packing: packing, unchangedEffects: unchangedEffects,
                                shaderStatus: shaderStatus)
        let count = (hazards.blurs.last?.at ?? -1) + 1
        prefix = Array(frame.instances.prefix(count))
        images = frame.imagePageRevisions
        glyphs = frame.glyphPageRevisions
        textEmitKey = frame.instanceStream?.textEmitKey
        untrackedAtlas = prefix.contains {
            ($0.params.y == KIND_IMAGE && frame.imagePageRevisions.isEmpty) ||
            ($0.params.y == KIND_GLYPH && frame.glyphPageRevisions.isEmpty)
        }
    }

    var storageBytes: Int {
        hazards.storageBytes + DamageMemory.bytes(prefix) + DamageMemory.bytes(images) + DamageMemory.bytes(glyphs)
    }

    mutating func trimUnused() {
        hazards.trimUnused()
        DamageMemory.trim(&prefix, floor: 64)
    }

    mutating func seed(epoch: UInt64) {
        self.epoch = epoch
        dirtyFrom = epoch == 0 ? 0 : .max
    }

    /// A disjoint update before a backdrop invalidates the affected tail
    /// until the next complete draw, even when the same pyramid lives on.
    mutating func check(previous: Self, rects: [DamageCull.Edges], physicalEpoch: UInt64,
                        destinationReadable: Bool = true) -> String? {
        var common = DamageHazards.commonPrefix(previous.prefix, prefix, through: prefix.count)
        if untrackedAtlas || previous.untrackedAtlas || images != previous.images ||
            glyphs != previous.glyphs || textEmitKey != previous.textEmitKey { common = 0 }
        epoch = physicalEpoch == previous.epoch ? physicalEpoch : 0
        dirtyFrom = epoch == 0 ? 0 : min(common, previous.dirtyFrom)
        return hazards.rejection(previous: previous.hazards, rects: rects, firstChanged: common,
                                 cachedBefore: dirtyFrom, destinationReadable: destinationReadable)
    }

    func rejectSlots(_ slots: [UInt32], instances: [RenderInstance],
                     held: [RenderInstance]?, rects: [DamageCull.Edges], physicalEpoch: UInt64) -> String? {
        if let reason = hazards.checkSlots(slots, current: instances, previous: held) { return reason }
        let common = slots.min().map { Int(clamping: $0) }
        let end = epoch != 0 && epoch == physicalEpoch ? dirtyFrom : 0
        return hazards.rejection(previous: hazards, rects: rects, firstChanged: common, cachedBefore: end)
    }
}

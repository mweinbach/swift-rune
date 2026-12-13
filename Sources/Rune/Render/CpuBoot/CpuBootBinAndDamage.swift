import Foundation
import RuneRef
#if canImport(simd)
import simd
#endif

/// Tile binning, layer planning, opaque culling, and tile damage hashing (`cpu_boot/bin.rs` + `cpu_boot/damage.rs`).
public enum CpuBootBin {
    public static let tileW: UInt32 = 64
    public static let tileH: UInt32 = 32
    public static let topLayer: UInt32 = UInt32.max

    public enum LayerShow: Sendable, Equatable {
        case hidden
        case flat
        case render
        case inlineCutout(Int)

        var isInlineCutout: Bool {
            if case .inlineCutout = self { return true }
            return false
        }
    }

    /// A layer turned a multiple of 90° (`RenderInstance.turned`, `#2213`).
    public struct LayerTurn: Sendable, Equatable {
        /// The turn's cosine and sine, exactly `0` or `±1`.
        public var cs: SIMD2<Float>
        public var pivot: SIMD2<Float>
        /// Upright contents' pixel bounds `[x0, y0, x1, y1)`, which may reach outside the window.
        public var target: SIMD4<Int32>
    }

    /// How far from a multiple of 90° a turn may be and still count as a quarter turn.
    public static let quarterEps: Float = 1e-4

    /// Returns `(cos, sin)` and `pivot` when `inst` is a 90° quarter-turn layer (not cached, not additive).
    public static func quarterTurn(_ inst: RenderInstance) -> (cs: SIMD2<Float>, pivot: SIMD2<Float>)? {
        if inst.isAffineLayer || inst.isPerspectiveLayer { return nil }
        let angle = inst.border.y
        if angle == 0.0 || !angle.isFinite || inst.params.w == 1.0 || inst.layerBlend == .plusLighter {
            return nil
        }
        let k = angle / (Float.pi * 0.5)
        let kr = k.rounded()
        if abs(k - kr) > quarterEps { return nil }
        let m = ((Int(kr.truncatingRemainder(dividingBy: 4)) % 4) + 4) % 4
        let cs: SIMD2<Float>
        switch m {
        case 0: cs = SIMD2<Float>(1, 0)
        case 1: cs = SIMD2<Float>(0, 1)
        case 2: cs = SIMD2<Float>(-1, 0)
        default: cs = SIMD2<Float>(0, -1)
        }
        return (cs, SIMD2<Float>(inst.border.z, inst.border.w))
    }

    /// Rotates axis-aligned `[x0, y0, x1, y1]` clockwise by `cs = (cos, sin)` around `pivot`.
    public static func turnRect(_ r: SIMD4<Float>, cs: SIMD2<Float>, pivot: SIMD2<Float>) -> SIMD4<Float> {
        var minX = Float.infinity
        var minY = Float.infinity
        var maxX = -Float.infinity
        var maxY = -Float.infinity
        let corners: [(Float, Float)] = [(r.x, r.y), (r.z, r.y), (r.x, r.w), (r.z, r.w)]
        for (x, y) in corners {
            let dx = x - pivot.x
            let dy = y - pivot.y
            let qx = pivot.x + cs.x * dx - cs.y * dy
            let qy = pivot.y + cs.y * dx + cs.x * dy
            minX = min(minX, qx)
            minY = min(minY, qy)
            maxX = max(maxX, qx)
            maxY = max(maxY, qy)
        }
        return SIMD4<Float>(minX, minY, maxX, maxY)
    }

    public struct PlannedLayer: Sendable, Equatable {
        public var begin: UInt32
        public var end: UInt32
        public var show: LayerShow
        public var bounds: SIMD4<Int32>
        public var additive: Bool
        public var blendMode: BlendMode = .normal
        public var hole: SIMD4<Float>
        public var turn: LayerTurn? = nil
        var cacheRef: CpuLayerRef? = nil
    }

    public struct Solid: Sendable, Equatable {
        public var edges: SIMD4<Float>
        public var radii: SIMD4<Float>
        public var inset: Float

        public func hBands() -> (Float, Float) {
            let rotated = Solid(edges: edges, radii: SIMD4(radii.x, radii.w, radii.z, radii.y), inset: inset)
            return rotated.bands()
        }

        public func bands() -> (Float, Float) {
            let m = min((edges.z - edges.x) * 0.5, (edges.w - edges.y) * 0.5)
            func reach(_ r: Float) -> Float { r < 0 ? cornerExtent(-min(-r, m)) : min(r, m) }
            let r0 = reach(radii.x)
            let r1 = reach(radii.y)
            let r2 = reach(radii.z)
            let r3 = reach(radii.w)
            return (max(max(r0, r1), inset), max(max(r3, r2), inset))
        }

        public func span(at y: Float) -> (Float, Float) {
            let top = y - edges.y
            let bottom = edges.w - y
            let t = inset
            if top < t || bottom < t { return emptySpan }
            let m = min((edges.z - edges.x) * 0.5, (edges.w - edges.y) * 0.5)
            func reach(_ r: Float) -> Float { r < 0 ? cornerExtent(-min(-r, m)) : min(r, m) }
            let middle = edges.y + (edges.w - edges.y) * 0.5
            let tolerance = max(abs(edges.y), abs(edges.w)) * (4 * Float.ulpOfOne)
            let rl: Float, rr: Float
            if y < middle - tolerance {
                rl = reach(radii.x)
                rr = reach(radii.y)
            } else if y > middle + tolerance {
                rl = reach(radii.w)
                rr = reach(radii.z)
            } else {
                // Either vertical corner can own a rounded midpoint sample
                // after conversion between a center and two edge coordinates.
                rl = max(reach(radii.x), reach(radii.w))
                rr = max(reach(radii.y), reach(radii.z))
            }
            let near = min(top, bottom)
            let a = edges.x + (rl > 0 && near <= rl + tolerance ? max(rl, t) : t)
            let b = edges.z - (rr > 0 && near <= rr + tolerance ? max(rr, t) : t)
            return (a, b)
        }
    }

    public static let emptySpan: (Float, Float) = (.infinity, -.infinity)

    @inline(__always)
    public static func intersect(_ a: (Float, Float), _ b: (Float, Float)) -> (Float, Float) {
        (max(a.0, b.0), min(a.1, b.1))
    }

    public static func clipSpan(_ clip: CpuBootShade.Clip, y: Float) -> (Float, Float) {
        let c = clip.rect
        guard c.z > c.x, c.w > c.y else { return emptySpan }
        let inset = clip.inset()
        if y < c.y + inset.y || y > c.w - inset.w { return emptySpan }
        let edges = (c.x + inset.x, c.z - inset.z)
        guard let radii = clip.radii else { return edges }
        return intersect(edges, Solid(edges: c, radii: radii, inset: 0.5).span(at: y))
    }

    public static func interior(_ i: RenderInstance) -> Solid? {
        guard i.boxSlant == 0 else { return nil }
        let edges = SIMD4<Float>(i.rect.x, i.rect.y, i.rect.x + i.rect.z, i.rect.y + i.rect.w)
        let soft = max(i.params.z, 0.5)
        let bw = i.params.x
        if bw <= 0.0 {
            return Solid(edges: edges, radii: i.radii, inset: soft)
        }
        if i.params.y == KIND_RECT && CpuBootShade.hasSides(i) {
            let half = SIMD2<Float>(i.rect.z * 0.5, i.rect.w * 0.5)
            let center = SIMD2<Float>(i.rect.x + half.x, i.rect.y + half.y)
            let (c, ih, radii) = CpuBootShade.sidesInner(i, center: center, half: half)
            return Solid(edges: SIMD4<Float>(c.x - ih.x, c.y - ih.y, c.x + ih.x, c.y + ih.y), radii: radii, inset: soft)
        }
        return Solid(edges: edges, radii: i.radii, inset: soft + bw)
    }

    public static func opaqueBox(_ i: RenderInstance) -> Solid? {
        guard i.params.y == KIND_RECT && i.fill.w >= 1.0 && i.boxSlant == 0 else { return nil }
        return interior(i)
    }

    public static func covers(_ solid: Solid?, clip: CpuBootShade.Clip, r: SIMD4<Float>) -> Bool {
        let x0 = r.x + 0.5
        let x1 = r.z - 0.5
        for y in [r.y + 0.5, r.w - 0.5] {
            let span: (Float, Float)
            if let s = solid {
                span = intersect(s.span(at: y), clipSpan(clip, y: y))
            } else {
                span = clipSpan(clip, y: y)
            }
            if !(span.0 <= x0 && span.1 >= x1) {
                return false
            }
        }
        return true
    }

    public static func pixelBounds(_ i: RenderInstance, width w: Int32, height h: Int32) -> SIMD4<Int32> {
        // Effect markers emit no base quad. Their CPU replacement still needs a tile range.
        if i.params.y == KIND_EFFECT {
            return i.effectFallbackRect()?.pixelBounds(width: w, height: h) ?? .zero
        }
        return i.pixelBounds(width: w, height: h)
    }

    public struct OpenLayer: Sendable {
        var at: Int
        var edges: SIMD4<Float>
        var clip: SIMD4<Float>
        var limit: SIMD4<Float>
        var cache: Bool
        var turn: (cs: SIMD2<Float>, pivot: SIMD2<Float>)?
    }

    /// Reusable scratch allocations for `Bins.refill(for:scratch:)` (`cpu_boot/bin.rs::BinsScratch`, `#29ffe62bb`).
    public struct BinsScratch: Sendable {
        var first: [UInt32] = []
        var at: [UInt32] = []
        var stack: [(SIMD4<Int32>, UInt32)] = []
        var open: [OpenLayer] = []

        public init() {}

        public mutating func clear() {
            first.removeAll(keepingCapacity: true)
            at.removeAll(keepingCapacity: true)
            stack.removeAll(keepingCapacity: true)
            open.removeAll(keepingCapacity: true)
        }
    }

    public struct Bins: Sendable {
        public var cols: UInt32 = 0
        public var rows: UInt32 = 0
        public var start: [UInt32] = []
        public var index: [UInt32] = []
        public var bounds: [SIMD4<Int32>] = []
        public var covered: [Bool] = []
        public var within: [UInt32] = []
        public var blurs: [(UInt32, CpuBootBackdrop.Record)] = []
        public var quiet: [Bool] = []
        public var culled: Int = 0
        public private(set) var inlineCutouts: [InlineCutoutDraw] = []
        public var layers: [PlannedLayer] = []
        public var scope: [UInt32: UInt32] = [:]

        public init() {}

        public init(
            cols: UInt32,
            rows: UInt32,
            start: [UInt32],
            index: [UInt32],
            bounds: [SIMD4<Int32>],
            covered: [Bool],
            within: [UInt32],
            blurs: [(UInt32, CpuBootBackdrop.Record)],
            quiet: [Bool],
            culled: Int,
            layers: [PlannedLayer],
            scope: [UInt32: UInt32]
        ) {
            self.cols = cols
            self.rows = rows
            self.start = start
            self.index = index
            self.bounds = bounds
            self.covered = covered
            self.within = within
            self.blurs = blurs
            self.quiet = quiet
            self.culled = culled
            self.layers = layers
            self.scope = scope
        }

        public var tileCount: Int { Int(cols * rows) }
        public var totalBinned: Int { index.count }

        public func tile(_ t: Int) -> ArraySlice<UInt32> {
            let a = Int(start[t])
            let b = Int(start[t + 1])
            return index[a..<b]
        }

        /// Clears all binned data while preserving backing array capacities for subsequent frames (`Bins::clear`).
        public mutating func clear() {
            cols = 0
            rows = 0
            start.removeAll(keepingCapacity: true)
            index.removeAll(keepingCapacity: true)
            bounds.removeAll(keepingCapacity: true)
            covered.removeAll(keepingCapacity: true)
            within.removeAll(keepingCapacity: true)
            blurs.removeAll(keepingCapacity: true)
            quiet.removeAll(keepingCapacity: true)
            culled = 0
            inlineCutouts.removeAll(keepingCapacity: true)
            layers.removeAll(keepingCapacity: true)
            scope.removeAll(keepingCapacity: true)
        }

        public static func build(for scene: CpuBootScene) -> Bins {
            var bins = Bins()
            var scratch = BinsScratch()
            bins.refill(for: scene, scratch: &scratch)
            return bins
        }

        /// Rebuilds tile bins in place using reusable `scratch` buffers (`Bins::refill`, `#29ffe62bb`).
        private mutating func resolveCutouts(_ instances: [RenderInstance]) {
            inlineCutouts.removeAll(keepingCapacity: true)
            var open = [Int]()
            for index in layers.indices {
                let outer = layers[index]
                while let last = open.last, layers[last].end < outer.begin { open.removeLast() }
                let additiveParent = open.last.map { layers[$0].additive } ?? false
                open.append(index)
                guard !additiveParent, outer.show == .render, outer.hole.w > 0,
                      let draw = InlineCutoutDraw.match(instances, begin: Int(outer.begin), end: Int(outer.end)),
                      index + Int(draw.holeCount) <= layers.count else { continue }
                let range = index..<(index + Int(draw.holeCount))
                guard range.allSatisfy({ k in
                    let l = layers[k], offset = UInt32(k - index)
                    return l.begin == outer.begin + offset && l.end == outer.end - offset
                        && l.show == .render && !l.additive && l.blendMode.isNormal
                        && l.turn == nil && l.cacheRef == nil
                }) else { continue }
                layers[index].show = .inlineCutout(inlineCutouts.count)
                inlineCutouts.append(draw)
                for child in range.dropFirst() { layers[child].show = .hidden }
            }
        }

        public mutating func refill(for scene: CpuBootScene, scratch: inout BinsScratch) {
            var atlas = CpuBootAtlasDamage()
            refill(for: scene, scratch: &scratch, cache: nil, wide: CpuBootSpawnExec(1), atlas: &atlas)
        }

        mutating func refill(for scene: CpuBootScene, scratch: inout BinsScratch, cache: CpuLayerCache?,
                             wide: any CpuBootExec, atlas: inout CpuBootAtlasDamage) {
            let w = UInt32(max(0, scene.size.0))
            let h = UInt32(max(0, scene.size.1))
            let cols = (w + tileW - 1) / tileW
            let rows = (h + tileH - 1) / tileH
            let tiles = Int(cols * rows)

            self.cols = cols
            self.rows = rows
            Self.planLayersInto(scene.instances, viewport: (w, h), plans: &layers, scope: &scope, open: &scratch.open)
            cache?.plan(scene: scene, layers: &layers, wide: wide, atlas: &atlas)
            resolveCutouts(scene.instances)
            bounds.removeAll(keepingCapacity: true)
            bounds.reserveCapacity(scene.instances.count)
            let parallel = wide.threads > 1 && scene.instances.count >= CpuBootParallel.instanceThreshold
            var cursor = 0
            while cursor < scene.instances.count {
                let inst = scene.instances[cursor]
                if inst.params.y == KIND_LAYER, let p = scope[UInt32(cursor)], layers[Int(p)].cacheRef != nil || layers[Int(p)].show.isInlineCutout {
                    let end = Int(layers[Int(p)].end)
                    bounds.append(contentsOf: repeatElement(.zero, count: end - cursor + 1))
                    cursor = end + 1
                } else if parallel && inst.params.y != KIND_LAYER && inst.params.y != KIND_LAYER_END {
                    let first = cursor
                    repeat { cursor += 1 }
                    while cursor < scene.instances.count && scene.instances[cursor].params.y != KIND_LAYER
                        && scene.instances[cursor].params.y != KIND_LAYER_END
                    if cursor - first >= CpuBootParallel.instanceThreshold {
                        bounds.append(contentsOf: repeatElement(.zero, count: cursor - first))
                        CpuBootParallel.fill(&bounds, range: first..<cursor, chunk: CpuBootParallel.instanceChunk,
                                             exec: wide) { i in
                            pixelBounds(scene.instances[i], width: Int32(w), height: Int32(h))
                        }
                    } else {
                        for i in first..<cursor {
                            bounds.append(pixelBounds(scene.instances[i], width: Int32(w), height: Int32(h)))
                        }
                    }
                } else {
                    bounds.append(pixelBounds(inst, width: Int32(w), height: Int32(h)))
                    cursor += 1
                }
            }

            func cut(_ a: SIMD4<Int32>, _ b: SIMD4<Int32>) -> SIMD4<Int32> {
                let r = SIMD4<Int32>(max(a.x, b.x), max(a.y, b.y), min(a.z, b.z), min(a.w, b.w))
                return (r.z > r.x && r.w > r.y) ? r : .zero
            }

            within.removeAll(keepingCapacity: true)
            within.append(contentsOf: repeatElement(topLayer, count: scene.instances.count))
            scratch.stack.removeAll(keepingCapacity: true)
            var n = 0
            while n < scene.instances.count {
                let inside = scratch.stack.last?.0
                within[n] = scratch.stack.last?.1 ?? topLayer
                if let p = scope[UInt32(n)] {
                    let l = layers[Int(p)]
                    if scene.instances[n].params.y == KIND_LAYER {
                        switch l.show {
                        case .hidden:
                            let endIdx = min(max(Int(l.end), n), bounds.count - 1)
                            for m in n...endIdx { bounds[m] = .zero }
                            n = endIdx + 1
                            continue
                        case .flat:
                            bounds[n] = .zero
                            let i = scene.instances[n]
                            let scissor: SIMD4<Int32>
                            if !(i.clip.z > i.clip.x && i.clip.w > i.clip.y) {
                                scissor = .zero
                            } else if i.clip == NO_CLIP {
                                scissor = inside ?? SIMD4<Int32>(0, 0, Int32(w), Int32(h))
                            } else {
                                let sx0 = Int32(min(max(floorf(i.clip.x), 0.0), Float(w)))
                                let sy0 = Int32(min(max(floorf(i.clip.y), 0.0), Float(h)))
                                let sx1 = Int32(min(max(ceilf(i.clip.z), 0.0), Float(w)))
                                let sy1 = Int32(min(max(ceilf(i.clip.w), 0.0), Float(h)))
                                let s = (sx1 > sx0 && sy1 > sy0) ? SIMD4<Int32>(sx0, sy0, sx1, sy1) : .zero
                                scissor = inside.map { cut(s, $0) } ?? s
                            }
                            scratch.stack.append((scissor, within[n]))
                        case .render, .inlineCutout:
                            if l.turn != nil || l.cacheRef != nil || l.show.isInlineCutout {
                                // The closing marker draws the entire scope, including any inline leaf.
                                let endIdx = min(Int(l.end), bounds.count - 1)
                                for m in n..<endIdx { bounds[m] = .zero }
                                bounds[endIdx] = inside.map { cut(l.bounds, $0) } ?? l.bounds
                                within[endIdx] = within[n]
                                n = endIdx + 1
                                continue
                            }
                            bounds[n] = inside.map { cut(l.bounds, $0) } ?? l.bounds
                            scratch.stack.append((bounds[n], p))
                        }
                    } else {
                        let popped = scratch.stack.popLast()
                        bounds[n] = (l.show == .render) ? (popped?.0 ?? .zero) : .zero
                        within[n] = scratch.stack.last?.1 ?? topLayer
                    }
                } else if let inside {
                    bounds[n] = cut(bounds[n], inside)
                }
                n += 1
            }

            blurs.removeAll(keepingCapacity: true)
            quiet.removeAll(keepingCapacity: true)
            quiet.append(contentsOf: repeatElement(false, count: tiles))
            var layerDepth = 0
            for (idx, inst) in scene.instances.enumerated() {
                if inst.params.y == KIND_LAYER {
                    layerDepth += 1
                } else if inst.params.y == KIND_LAYER_END {
                    layerDepth = max(0, layerDepth - 1)
                } else if inst.params.y == KIND_BACKDROP_BLUR {
                    if layerDepth > 0 {
                        bounds[idx] = .zero
                        continue
                    }
                    bounds[idx] = CpuBootBackdrop.bounds(inst, viewport: (w, h))
                    if let rec = CpuBootBackdrop.plan(inst, viewport: (w, h)) {
                        for t in regionTiles(rec.region, cols: cols, rows: rows) {
                            quiet[t] = true
                        }
                        blurs.append((UInt32(idx), rec))
                    }
                }
            }

            scratch.first.removeAll(keepingCapacity: true)
            scratch.first.append(contentsOf: repeatElement(0, count: tiles))
            for (idx, inst) in scene.instances.enumerated() {
                let b = bounds[idx]
                if b.z <= b.x || b.w <= b.y || within[idx] != topLayer { continue }
                guard let solid = opaqueBox(inst) else { continue }
                let clip = CpuBootShade.Clip.ofStops(inst, scene.fadeStops)
                let (tx0, tx1, ty0, ty1) = coveredRange(b, size: scene.size)
                if tx0 >= tx1 || ty0 >= ty1 { continue }
                for ty in ty0..<ty1 {
                    let y0 = Float(ty * tileH) + 0.5
                    let y1 = Float(min((ty + 1) * tileH, h)) - 0.5
                    let topSpan = intersect(solid.span(at: y0), clipSpan(clip, y: y0))
                    let botSpan = intersect(solid.span(at: y1), clipSpan(clip, y: y1))
                    for tx in tx0..<tx1 {
                        let tIdx = Int(ty * cols + tx)
                        if quiet[tIdx] { continue }
                        let x0 = Float(tx * tileW) + 0.5
                        let x1 = Float(min((tx + 1) * tileW, w)) - 0.5
                        if topSpan.0 <= x0 && topSpan.1 >= x1 && botSpan.0 <= x0 && botSpan.1 >= x1 {
                            scratch.first[tIdx] = UInt32(idx) + 1
                        }
                    }
                }
            }

            start.removeAll(keepingCapacity: true)
            start.append(contentsOf: repeatElement(0, count: tiles + 1))
            var culledCount = 0
            for idx in 0..<scene.instances.count {
                let b = bounds[idx]
                if b.z <= b.x || b.w <= b.y { continue }
                let idPlusOne = UInt32(idx) + 1
                let txStart = UInt32(b.x) / tileW
                let txEnd = (UInt32(b.z) + tileW - 1) / tileW
                let tyStart = UInt32(b.y) / tileH
                let tyEnd = (UInt32(b.w) + tileH - 1) / tileH
                for ty in tyStart..<tyEnd {
                    for tx in txStart..<txEnd {
                        let t = Int(ty * cols + tx)
                        if idPlusOne >= scratch.first[t] {
                            start[t + 1] += 1
                        } else {
                            culledCount += 1
                        }
                    }
                }
            }
            for t in 0..<tiles {
                start[t + 1] += start[t]
            }
            self.culled = culledCount

            index.removeAll(keepingCapacity: true)
            index.append(contentsOf: repeatElement(0, count: Int(start[tiles])))
            scratch.at.removeAll(keepingCapacity: true)
            scratch.at.append(contentsOf: start)
            for idx in 0..<scene.instances.count {
                let b = bounds[idx]
                if b.z <= b.x || b.w <= b.y { continue }
                let idPlusOne = UInt32(idx) + 1
                let txStart = UInt32(b.x) / tileW
                let txEnd = (UInt32(b.z) + tileW - 1) / tileW
                let tyStart = UInt32(b.y) / tileH
                let tyEnd = (UInt32(b.w) + tileH - 1) / tileH
                for ty in tyStart..<tyEnd {
                    for tx in txStart..<txEnd {
                        let t = Int(ty * cols + tx)
                        if idPlusOne >= scratch.first[t] {
                            index[Int(scratch.at[t])] = UInt32(idx)
                            scratch.at[t] += 1
                        }
                    }
                }
            }

            covered.removeAll(keepingCapacity: true)
            covered.reserveCapacity(tiles)
            for f in scratch.first {
                covered.append(f > 0)
            }
        }

        /// Whether a layer's clip can be applied as a hardware scissor without isolating into an
        /// offscreen target: unclipped, or an integer-aligned square rectangle with no fade (`#1212`).
        public static func isScissorClip(_ clip: SIMD4<Float>, fade: SIMD4<UInt32>) -> Bool {
            if clip == NO_CLIP { return true }
            return fade == .zero
                && abs(clip.x - clip.x.rounded()) < 1e-3
                && abs(clip.y - clip.y.rounded()) < 1e-3
                && abs(clip.z - clip.z.rounded()) < 1e-3
                && abs(clip.w - clip.w.rounded()) < 1e-3
        }

        public static func planLayers(_ instances: [RenderInstance], viewport: (UInt32, UInt32)) -> ([PlannedLayer], [UInt32: UInt32]) {
            var plans: [PlannedLayer] = []
            var scope: [UInt32: UInt32] = [:]
            var open: [OpenLayer] = []
            planLayersInto(instances, viewport: viewport, plans: &plans, scope: &scope, open: &open)
            return (plans, scope)
        }

        public static func planLayersInto(
            _ instances: [RenderInstance],
            viewport: (UInt32, UInt32),
            plans: inout [PlannedLayer],
            scope: inout [UInt32: UInt32],
            open: inout [OpenLayer]
        ) {
            plans.removeAll(keepingCapacity: true)
            scope.removeAll(keepingCapacity: true)
            open.removeAll(keepingCapacity: true)

            for (idx, i) in instances.enumerated() {
                if i.params.y == KIND_LAYER {
                    let parent = open.last?.at
                    let limit: SIMD4<Float>
                    if let p = open.last {
                        limit = SIMD4<Float>(max(p.clip.x, p.limit.x), max(p.clip.y, p.limit.y), min(p.clip.z, p.limit.z), min(p.clip.w, p.limit.w))
                    } else {
                        limit = NO_CLIP
                    }
                    let opacity = min(max(i.fill.w, 0.0), 1.0)
                    let hidden = opacity == 0.0 || !(i.clip.z > i.clip.x && i.clip.w > i.clip.y)
                        || (parent.map { plans[$0].show == .hidden } ?? false)
                    let cache = i.params.w == 1.0
                    let additive = i.layerBlend == .plusLighter
                    let blendMode = i.layerBlendMode
                    let additiveParent = parent.map { plans[$0].additive } ?? false
                    let hole = cache ? SIMD4<Float>.zero : i.radii
                    let qt = quarterTurn(i)
                    let flat = qt == nil && !cache && !i.layerIsolated && i.layerFadeStops == nil && opacity == 1.0 && !additive && !additiveParent && blendMode.isNormal && i.fade.w == 0
                        && isScissorClip(i.clip, fade: i.fade) && hole.w == 0.0
                    let show: LayerShow = hidden ? .hidden : (flat ? .flat : .render)
                    scope[UInt32(idx)] = UInt32(plans.count)
                    open.append(OpenLayer(
                        at: plans.count,
                        edges: SIMD4<Float>(i.rect.x, i.rect.y, i.rect.x + i.rect.z, i.rect.y + i.rect.w),
                        clip: i.clip,
                        limit: limit,
                        cache: cache,
                        turn: qt
                    ))
                    plans.append(PlannedLayer(begin: UInt32(idx), end: 0, show: show, bounds: .zero, additive: additive, blendMode: blendMode, hole: hole, turn: nil))
                } else if i.params.y == KIND_LAYER_END {
                    guard let o = open.popLast() else { continue }
                    scope[UInt32(idx)] = UInt32(o.at)
                    let e = o.edges
                    plans[o.at].end = UInt32(idx)
                    guard plans[o.at].show != .hidden else { continue }
                    // A visible non-normal child turns its direct scope into a
                    // transparent group. Do this after clip and turn rejection.
                    defer {
                        if let parent = open.last?.at, plans[parent].show == .flat,
                           plans[o.at].show != .hidden, !plans[o.at].blendMode.isNormal {
                            plans[parent].show = .render
                        }
                    }
                    if let qt = o.turn {
                        let winClip = SIMD4<Float>(
                            max(0.0, max(o.clip.x, o.limit.x)),
                            max(0.0, max(o.clip.y, o.limit.y)),
                            min(Float(viewport.0), min(o.clip.z, o.limit.z)),
                            min(Float(viewport.1), min(o.clip.w, o.limit.w))
                        )
                        guard winClip.z > winClip.x, winClip.w > winClip.y else {
                            plans[o.at].show = .hidden
                            continue
                        }
                        let turnedBack = turnRect(winClip, cs: SIMD2<Float>(qt.cs.x, -qt.cs.y), pivot: qt.pivot)
                        let upright = SIMD4<Float>(
                            floorf(max(e.x, turnedBack.x)),
                            floorf(max(e.y, turnedBack.y)),
                            ceilf(min(e.z, turnedBack.z)),
                            ceilf(min(e.w, turnedBack.w))
                        )
                        if upright.z <= upright.x || upright.w <= upright.y {
                            plans[o.at].show = .hidden
                        } else {
                            let target = SIMD4<Int32>(Int32(upright.x), Int32(upright.y), Int32(upright.z), Int32(upright.w))
                            let screenEdges = turnRect(upright, cs: qt.cs, pivot: qt.pivot)
                            let shown = SIMD4<Float>(
                                max(0.0, floorf(max(screenEdges.x, winClip.x))),
                                max(0.0, floorf(max(screenEdges.y, winClip.y))),
                                min(Float(viewport.0), ceilf(min(screenEdges.z, winClip.z))),
                                min(Float(viewport.1), ceilf(min(screenEdges.w, winClip.w)))
                            )
                            if shown.z <= shown.x || shown.w <= shown.y {
                                plans[o.at].show = .hidden
                            } else {
                                plans[o.at].bounds = SIMD4<Int32>(Int32(shown.x), Int32(shown.y), Int32(shown.z), Int32(shown.w))
                                plans[o.at].turn = LayerTurn(cs: qt.cs, pivot: qt.pivot, target: target)
                                if !open.isEmpty && !open[open.count - 1].cache {
                                    let pe = open[open.count - 1].edges
                                    open[open.count - 1].edges = SIMD4<Float>(min(pe.x, screenEdges.x), min(pe.y, screenEdges.y), max(pe.z, screenEdges.z), max(pe.w, screenEdges.w))
                                }
                            }
                        }
                        continue
                    }
                    let x0 = max(0.0, max(e.x, max(o.clip.x, o.limit.x)))
                    let y0 = max(0.0, max(e.y, max(o.clip.y, o.limit.y)))
                    let x1 = min(Float(viewport.0), min(e.z, min(o.clip.z, o.limit.z)))
                    let y1 = min(Float(viewport.1), min(e.w, min(o.clip.w, o.limit.w)))
                    guard x1 > x0, y1 > y0 else {
                        plans[o.at].show = .hidden
                        continue
                    }
                    let vis = SIMD4<Float>(floorf(x0), floorf(y0), ceilf(x1), ceilf(y1))
                    let edges = o.cache
                        ? SIMD4<Float>(floorf(e.x), floorf(e.y), ceilf(e.z), ceilf(e.w))
                        : vis
                    let shown = SIMD4<Float>(max(0.0, edges.x), max(0.0, edges.y), min(Float(viewport.0), edges.z), min(Float(viewport.1), edges.w))
                    plans[o.at].bounds = SIMD4<Int32>(Int32(shown.x), Int32(shown.y), Int32(shown.z), Int32(shown.w))
                    if edges.z <= edges.x || edges.w <= edges.y || (o.cache && (vis.z <= vis.x || vis.w <= vis.y)) {
                        plans[o.at].show = .hidden
                    }
                    if !open.isEmpty && !open[open.count - 1].cache {
                        let pe = open[open.count - 1].edges
                        open[open.count - 1].edges = SIMD4<Float>(min(pe.x, edges.x), min(pe.y, edges.y), max(pe.z, edges.z), max(pe.w, edges.w))
                    }
                } else if !open.isEmpty && !open[open.count - 1].cache {
                    var rect = i.rect
                    if i.params.y == KIND_GLYPH && i.params.x != 0.0 {
                        let s = sinf(i.params.x)
                        let c = cosf(i.params.x)
                        let rw = abs(c) * rect.z + abs(s) * rect.w
                        let rh = abs(s) * rect.z + abs(c) * rect.w
                        rect = SIMD4<Float>(rect.x + (rect.z - rw) * 0.5, rect.y + (rect.w - rh) * 0.5, rw, rh)
                    }
                    let k = i.params.y
                    let grow: Float
                    if k == KIND_GLYPH { grow = 0.0 }
                    else if k == KIND_SHADOW { grow = i.params.z * 3.0 + 1.0 }
                    else if k == KIND_EFFECT { grow = i.params.z + 1.0 }
                    else if k == KIND_RECT || k == KIND_GRADIENT || k == KIND_DASHED || k == KIND_RADIAL { grow = 1.0 + i.params.z * 2.0 }
                    else { grow = 1.0 }
                    let add = SIMD4<Float>(
                        max(rect.x - grow, i.clip.x),
                        max(rect.y - grow, i.clip.y),
                        min(rect.x + rect.z + grow, i.clip.z),
                        min(rect.y + rect.w + grow, i.clip.w)
                    )
                    let pe = open[open.count - 1].edges
                    open[open.count - 1].edges = SIMD4<Float>(min(pe.x, add.x), min(pe.y, add.y), max(pe.z, add.z), max(pe.w, add.w))
                }
            }
            // A layer that was never closed draws nothing (nor any inner layers opened inside it):
            // its scope runs to the frame's end (`b5d991dda`).
            if let first = open.first?.at {
                let last = UInt32(max(0, instances.count - 1))
                for o in open {
                    plans[o.at].end = last
                }
                for idx in first..<plans.count {
                    plans[idx].show = .hidden
                }
            }
            open.removeAll(keepingCapacity: true)
        }
    }

    public static func regionTiles(_ reg: SIMD4<Float>, cols: UInt32, rows: UInt32) -> [Int] {
        let tx0 = UInt32(max(0, reg.x)) / tileW
        let tx1 = min((UInt32(max(0, ceilf(reg.z))) + tileW - 1) / tileW, cols)
        let ty0 = UInt32(max(0, reg.y)) / tileH
        let ty1 = min((UInt32(max(0, ceilf(reg.w))) + tileH - 1) / tileH, rows)
        if tx0 >= tx1 || ty0 >= ty1 { return [] }
        var out: [Int] = []
        for ty in ty0..<ty1 {
            for tx in tx0..<tx1 {
                out.append(Int(ty * cols + tx))
            }
        }
        return out
    }
}

// MARK: - Damage Hashing & Dirty Rect Merging (`cpu_boot/damage.rs`)

public enum CpuBootDamage {
    public struct InstanceHash: Sendable, Equatable {
        public fileprivate(set) var full: UInt64
        public let bounds: SIMD4<Int32>
        public let flat: SIMD4<Int32> // whole-pixel rect painted in one flat colour
        public let solid: Bool
        fileprivate let flatColor: UInt64
    }

    @inline(__always)
    private static func mixHash(_ h: UInt64, _ word: UInt32) -> UInt64 {
        (((h << 5) | (h >> 59)) ^ UInt64(word)) &* 0x517c_c1b7_2722_0a95
    }

    public static func hashWords(of inst: RenderInstance) -> UInt64 {
        var copy = inst
        return withUnsafeBytes(of: &copy) { raw in
            let words = raw.bindMemory(to: UInt32.self)
            var h: UInt64 = 0
            for w in words {
                h = ((h << 5 | h >> 59) ^ UInt64(w)) &* 0x517c_c1b7_2722_0a95
            }
            return h
        }
    }

    public static func hashInstance(_ scene: CpuBootScene, bins: CpuBootBin.Bins, index: Int) -> InstanceHash {
        var atlas = CpuBootAtlasDamage()
        _ = atlas.update(scene)
        return hashInstance(scene, bins: bins, index: index, atlas: &atlas)
    }

    static func hashInstance(_ scene: CpuBootScene, bins: CpuBootBin.Bins, index: Int,
                             atlas: inout CpuBootAtlasDamage) -> InstanceHash {
        let inst = scene.instances[index]
        let texels = inst.params.y == KIND_IMAGE || inst.params.y == KIND_GLYPH ? atlas.sample(inst) : 0
        return hashInstance(scene, bins: bins, index: index, texels: texels)
    }

    private static func hashInstance(_ scene: CpuBootScene, bins: CpuBootBin.Bins, index: Int,
                                     texels: UInt64) -> InstanceHash {
        let inst = scene.instances[index]
        let b = bins.bounds[index]
        var h = hashWords(of: inst)
        h = mixHash(mixHash(mixHash(mixHash(h, UInt32(bitPattern: b.x)), UInt32(bitPattern: b.y)),
                            UInt32(bitPattern: b.z)), UInt32(bitPattern: b.w))
        if inst.params.y == KIND_IMAGE || inst.params.y == KIND_GLYPH {
            h = mixHash(mixHash(h, UInt32(truncatingIfNeeded: texels)), UInt32(truncatingIfNeeded: texels >> 32))
            if inst.params.y == KIND_GLYPH { h = mixHash(h, UInt32(truncatingIfNeeded: scene.atlasResets)) }
        }
        if let p = bins.scope[UInt32(index)] {
            let l = bins.layers[Int(p)]
            h = mixHash(h, UInt32(truncatingIfNeeded: l.bounds.x))
            h = mixHash(h, UInt32(truncatingIfNeeded: l.bounds.y))
            h = mixHash(h, UInt32(truncatingIfNeeded: l.bounds.z))
            h = mixHash(h, UInt32(truncatingIfNeeded: l.bounds.w))
            h = mixHash(h, l.additive ? 1 : 0)
            h = mixHash(h, UInt32(l.blendMode.rawValue))
        }
        var flat = SIMD4<Int32>.zero
        var solid = false
        var flatColor: UInt64 = 0
        if inst.params.y == KIND_RECT, let s = CpuBootBin.interior(inst) {
            let clip = CpuBootShade.Clip.ofStops(inst, scene.fadeStops)
            let (top, bot) = s.bands()
            let inset = clip.inset()
            let clipBands = clip.radii.map { CpuBootBin.Solid(edges: clip.rect, radii: $0, inset: 0.5).bands() }
            let fx0 = ceilf(max(s.edges.x + s.inset, clip.rect.x + inset.x) - 0.5)
            let fy0 = ceilf(max(s.edges.y + top, clip.rect.y + max(inset.y, clipBands?.0 ?? 0)) - 0.5)
            let fx1 = floorf(min(s.edges.z - s.inset, clip.rect.z - inset.z) - 0.5) + 1.0
            let fy1 = floorf(min(s.edges.w - bot, clip.rect.w - max(inset.w, clipBands?.1 ?? 0)) - 0.5) + 1.0
            // Bounds already clip long off-screen geometry to the scene.
            // Clamp in float before converting to prevent overflowing Int32.
            let ix0 = Int32(min(Float(b.z), max(Float(b.x), fx0)))
            let iy0 = Int32(min(Float(b.w), max(Float(b.y), fy0)))
            let ix1 = Int32(max(Float(b.x), min(Float(b.z), fx1)))
            let iy1 = Int32(max(Float(b.y), min(Float(b.w), fy1)))
            if ix1 > ix0 && iy1 > iy0 {
                flat = SIMD4<Int32>(ix0, iy0, ix1, iy1)
                solid = inst.fill.w >= 1.0 && bins.within[index] == CpuBootBin.topLayer
                flatColor = mixHash(mixHash(mixHash(mixHash(0x5a5a, inst.fill.x.bitPattern),
                                                     inst.fill.y.bitPattern), inst.fill.z.bitPattern), inst.fill.w.bitPattern)
            }
        }
        return InstanceHash(full: h, bounds: b, flat: flat, solid: solid, flatColor: flatColor)
    }

    /// A cached or turned layer draws only through its closing marker.
    /// A cache hit hashes its opening marker and raster generation in constant time.
    static func hashes(_ scene: CpuBootScene, bins: CpuBootBin.Bins, atlas: inout CpuBootAtlasDamage,
                       into each: inout [InstanceHash], exec: any CpuBootExec = CpuBootSpawnExec(1)) {
        each.removeAll(keepingCapacity: true)
        each.reserveCapacity(scene.instances.count)
        let omitted = InstanceHash(full: 0, bounds: .zero, flat: .zero, solid: false, flatColor: 0)
        if exec.threads > 1 && scene.instances.count >= CpuBootParallel.instanceThreshold {
            // The atlas fingerprint cache is mutable and belongs to the
            // painting thread. Workers only read its sampled texel tokens.
            var samples: [UInt64] = []
            for (index, b) in bins.bounds.enumerated() where b.z > b.x && b.w > b.y {
                let inst = scene.instances[index]
                if inst.params.y == KIND_IMAGE || inst.params.y == KIND_GLYPH {
                    if samples.isEmpty { samples = .init(repeating: 0, count: scene.instances.count) }
                    samples[index] = atlas.sample(inst)
                }
            }
            let tokens = samples
            each.append(contentsOf: repeatElement(omitted, count: scene.instances.count))
            CpuBootParallel.fill(&each, range: bins.bounds.indices, chunk: CpuBootParallel.instanceChunk, exec: exec) { i in
                let b = bins.bounds[i]
                guard b.z > b.x && b.w > b.y else { return omitted }
                return hashInstance(scene, bins: bins, index: i, texels: tokens.isEmpty ? 0 : tokens[i])
            }
        } else {
            for (index, b) in bins.bounds.enumerated() {
                if b.z > b.x && b.w > b.y {
                    each.append(hashInstance(scene, bins: bins, index: index, atlas: &atlas))
                } else {
                    each.append(omitted)
                }
            }
        }
        func mix(_ h: UInt64, _ value: UInt64) -> UInt64 {
            mixHash(mixHash(h, UInt32(truncatingIfNeeded: value)), UInt32(truncatingIfNeeded: value >> 32))
        }
        for layer in bins.layers where (layer.show == .render || layer.show.isInlineCutout) && layer.end > layer.begin {
            let begin = Int(layer.begin), end = Int(layer.end)
            var h = each[end].full
            if let ref = layer.cacheRef {
                h = mix(h, hashInstance(scene, bins: bins, index: begin, atlas: &atlas).full)
                h = mix(mix(mix(h, ref.key.node), ref.key.signature), ref.generation)
                each[end].full = mix(h, UInt64(ref.width) | (UInt64(ref.height) << 32))
            } else if layer.turn != nil || layer.show.isInlineCutout {
                for k in begin..<end { h = mix(h, hashInstance(scene, bins: bins, index: k, atlas: &atlas).full) }
                each[end].full = h
            }
        }
    }

    static func tileHashes(_ scene: CpuBootScene, bins: CpuBootBin.Bins, each: [InstanceHash],
                           into output: inout [UInt64], exec: any CpuBootExec) {
        output.removeAll(keepingCapacity: true)
        output.reserveCapacity(bins.tileCount)
        if exec.threads > 1 && bins.totalBinned >= CpuBootParallel.binnedThreshold {
            output.append(contentsOf: repeatElement(0, count: bins.tileCount))
            CpuBootParallel.fill(&output, range: 0..<bins.tileCount, chunk: CpuBootParallel.tileChunk, exec: exec) { i in
                rehashTile(scene: scene, bins: bins, each: each, tile: i)
            }
        } else {
            for t in 0..<bins.tileCount {
                output.append(rehashTile(scene: scene, bins: bins, each: each, tile: t))
            }
        }
    }

    public static func rehashTile(scene: CpuBootScene, bins: CpuBootBin.Bins, each: [InstanceHash], tile: Int) -> UInt64 {
        let tx = UInt32(tile) % bins.cols
        let ty = UInt32(tile) / bins.cols
        let rx0 = Int32(tx * CpuBootBin.tileW)
        let ry0 = Int32(ty * CpuBootBin.tileH)
        let rx1 = Int32(min((tx + 1) * CpuBootBin.tileW, UInt32(scene.size.0)))
        let ry1 = Int32(min((ty + 1) * CpuBootBin.tileH, UInt32(scene.size.1)))
        var h = mixHash(mixHash(0, scene.clear.x.bitPattern), scene.clear.y.bitPattern)
        h = mixHash(mixHash(h, scene.clear.z.bitPattern), scene.clear.w.bitPattern)
        h = mixHash(mixHash(h, scene.fadeStops.x.bitPattern), scene.fadeStops.y.bitPattern)
        // Binning already discarded every draw behind a fully covering opaque box.
        if bins.covered[tile] { h = 0 }
        h = mixHash(h, bins.quiet[tile] ? 1 : 0)
        for n in bins.tile(tile) {
            let ih = each[Int(n)]
            let coversBounds = ih.bounds.x <= rx0 && ih.bounds.y <= ry0 && ih.bounds.z >= rx1 && ih.bounds.w >= ry1
            let flat = coversBounds && ih.flat.x <= rx0 && ih.flat.y <= ry0 && ih.flat.z >= rx1 && ih.flat.w >= ry1
            let token = flat ? ih.flatColor : ih.full
            h = ((h << 7 | h >> 57) ^ token) &* 0x517c_c1b7_2722_0a95
        }
        return h
    }

    /// Most paints coalesce into eight or fewer runs without heap scratch.
    /// Only the spill arrays survive between calls, never their old contents.
    struct RectScratch: Sendable {
        fileprivate var runs: [Bounds] = []
        fileprivate var candidates: [Nearest] = []
        fileprivate var peak = 0

        var capacity: Int { runs.capacity }

        mutating func trimUnused() {
            if runs.capacity > peak * 2 {
                runs = []
                runs.reserveCapacity(peak)
            }
            if candidates.capacity > peak * 2 {
                candidates = []
                candidates.reserveCapacity(peak)
            }
            peak = 0
        }
    }

    private static let inlineCount = 8

    public static func rects(dirtyTiles: [UInt32], cols: UInt32, size: (Int, Int), maxRects: Int) -> [[UInt32]] {
        var scratch = RectScratch()
        return rects(dirtyTiles: dirtyTiles, cols: cols, size: size, maxRects: maxRects, scratch: &scratch)
    }

    static func rects(dirtyTiles: [UInt32], cols: UInt32, size: (Int, Int), maxRects: Int,
                      scratch: inout RectScratch) -> [[UInt32]] {
        guard !dirtyTiles.isEmpty, cols > 0, maxRects > 0 else { return [] }
        return withUnsafeTemporaryAllocation(of: Bounds.self, capacity: inlineCount) { inline in
            var count = 0
            var index = 0
            defer {
                inline.baseAddress?.deinitialize(count: count)
                scratch.runs.removeAll(keepingCapacity: true)
                scratch.candidates.removeAll(keepingCapacity: true)
            }
            while index < dirtyTiles.count {
                let first = dirtyTiles[index]
                let row = first / cols
                var last = first
                index += 1
                while index < dirtyTiles.count, dirtyTiles[index] == last + 1, dirtyTiles[index] / cols == row {
                    last += 1
                    index += 1
                }
                let x0 = (first % cols) * CpuBootBin.tileW
                let x1 = min((last % cols + 1) * CpuBootBin.tileW, UInt32(size.0))
                let y0 = row * CpuBootBin.tileH
                let y1 = min((row + 1) * CpuBootBin.tileH, UInt32(size.1))
                let next = Bounds(x0, y0, x1, y1)
                func extends(_ box: Bounds) -> Bool {
                    box.x == x0 && box.z == x1 && box.w == y0
                }
                if scratch.runs.isEmpty {
                    if let i = inline[..<count].firstIndex(where: extends) {
                        inline[i].w = y1
                    } else if count < min(inlineCount, maxRects) {
                        inline.baseAddress!.advanced(by: count).initialize(to: next)
                        count += 1
                    } else {
                        scratch.runs.append(contentsOf: inline[..<count])
                        scratch.runs.append(next)
                    }
                } else if let i = scratch.runs.firstIndex(where: extends) {
                    scratch.runs[i].w = y1
                } else {
                    scratch.runs.append(next)
                }
            }
            if scratch.runs.isEmpty {
                return inline[..<count].map { [$0.x, $0.y, $0.z, $0.w] }
            }
            scratch.peak = max(scratch.peak, scratch.runs.count)
            merge(&scratch.runs, candidates: &scratch.candidates, maxRects: maxRects)
            return scratch.runs.map { [$0.x, $0.y, $0.z, $0.w] }
        }
    }

    static func add(_ rect: [UInt32], to rects: inout [[UInt32]], maxRects: Int) {
        guard maxRects > 0 else {
            rects.removeAll()
            return
        }
        if rects.count < maxRects {
            rects.append(rect)
            return
        }
        var boxes = rects.map { Bounds($0[0], $0[1], $0[2], $0[3]) }
        boxes.append(Bounds(rect[0], rect[1], rect[2], rect[3]))
        var candidates = [Nearest]()
        merge(&boxes, candidates: &candidates, maxRects: maxRects)
        rects = boxes.map { [$0.x, $0.y, $0.z, $0.w] }
    }

    fileprivate struct Nearest: Sendable {
        var index: Int = .max
        var cost: UInt64 = .max

        mutating func consider(_ candidate: Int, cost: UInt64) {
            if cost < self.cost || (cost == self.cost && candidate < index) {
                index = candidate
                self.cost = cost
            }
        }
    }

    fileprivate typealias Bounds = SIMD4<UInt32>

    private static func enclosing(_ a: Bounds, _ b: Bounds) -> Bounds {
        Bounds(min(a.x, b.x), min(a.y, b.y), max(a.z, b.z), max(a.w, b.w))
    }

    private static func area(_ b: Bounds) -> UInt64 {
        UInt64(b.z - b.x) * UInt64(b.w - b.y)
    }

    private static func waste(_ a: Bounds, _ b: Bounds) -> UInt64 {
        let combined = area(enclosing(a, b))
        let covered = area(a) + area(b)
        return combined > covered ? combined - covered : 0
    }

    private static func nearest(after i: Int, in bounds: [Bounds]) -> Nearest {
        var result = Nearest()
        for j in (i + 1)..<bounds.count {
            result.consider(j, cost: waste(bounds[i], bounds[j]))
            if result.cost == 0 { break }
        }
        return result
    }

    /// Preserve Rust's least-waste pair and tie order without rescanning every possible
    /// pair after each merge. Only two slots change: the union and the moved last rectangle.
    private static func merge(_ boxes: inout [Bounds], candidates: inout [Nearest], maxRects: Int) {
        guard boxes.count > maxRects else { return }
        candidates.reserveCapacity(boxes.count)
        for i in boxes.indices { candidates.append(nearest(after: i, in: boxes)) }
        while boxes.count > maxRects {
            var first = 0
            for i in 1..<(boxes.count - 1) where candidates[i].cost < candidates[first].cost {
                first = i
                if candidates[i].cost == 0 { break }
            }
            let second = candidates[first].index, last = boxes.count - 1
            boxes[first] = enclosing(boxes[first], boxes[second])
            boxes.swapAt(second, last)
            boxes.removeLast()
            candidates.removeLast()
            for i in boxes.indices {
                let old = candidates[i].index
                if i == first || i == second || old == first || old == second || old == last {
                    candidates[i] = nearest(after: i, in: boxes)
                } else {
                    if i < first {
                        candidates[i].consider(first, cost: waste(boxes[i], boxes[first]))
                    }
                    if i < second && second < boxes.count {
                        candidates[i].consider(second, cost: waste(boxes[i], boxes[second]))
                    }
                }
            }
        }
    }
}

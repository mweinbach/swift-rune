import Foundation

/// Commands and vertices are shared by the native backends. A command uses
/// three 16-byte vectors, matching RuneGLBlurAtlasRun. The per-instance work
/// record occupies an ordinary Rune instance, including its unused tail.
struct BlurAtlasBatch: Sendable {
    enum Op: UInt32 {
        case clear, capture, nested, directX, directY, prefilter, reducedX, reducedY, resolve, composite
    }

    struct Run: Sendable {
        var key: SIMD4<UInt32>      // operation, page, source page, first instance
        var args: SIMD4<UInt32>     // count, marker start, marker end, reserved
        var scissor: SIMD4<UInt32>  // top-left origin, width, height
        var op: Op { Op(rawValue: key.x)! }
        var page: Int { Int(key.y) }
        var source: Int { Int(key.z) }
        var range: Range<Int> { Int(key.w)..<Int(key.w + args.x) }
    }

    let plan: BlurAtlasPlan
    private(set) var commands: [Run] = []
    private(set) var instances: [RenderInstance] = []
    private(set) var firstComposite = 0

    private struct Quad {
        let page: Int
        let index: Int
        var instance: RenderInstance
    }

    private mutating func command(_ op: Op, page: Int, source: Int = 0,
                                  instance: RenderInstance?, scissor: SIMD4<UInt32>,
                                  begin: UInt32 = 0, end: UInt32 = 0, join: Bool = true) {
        let start = UInt32(instances.count)
        if let instance { instances.append(instance) }
        if join, instance != nil, let last = commands.last, last.op == op,
           last.page == page, last.source == source, last.scissor == scissor,
           last.key.w + last.args.x == start, op != .composite || last.args.z + 1 == begin {
            commands[commands.count - 1].args.x += 1
            commands[commands.count - 1].args.z = end
            return
        }
        commands.append(Run(key: [op.rawValue, UInt32(page), UInt32(source), start],
                            args: [instance == nil ? 0 : 1, begin, end, 0], scissor: scissor))
    }

    private static func composite(_ scope: LayerPlanScope, tile: BlurAtlasPlan.Tile) -> RenderInstance {
        let rect = LayerPlannerConstants.rectOf(scope.edges)
        var instance = RenderInstance.beginLayer(bounds: rect, clip: scope.clip)
        instance.fill.w = scope.opacity
        instance.fade = scope.fade
        instance.radii = scope.hole
        instance.uv = tile.rect
        instance.params.z = 0
        if tile.tier == .small {
            let (center, pairs) = makeSmallTaps(scope.blur)
            instance.params.z = center
            instance.border = pairs
        }
        return instance
    }

    /// Store paired tap offsets once per quad. For very large effective radii
    /// the shader reconstructs the Gaussian using the supplied normalization.
    private static func filter(_ op: Op, tile: BlurAtlasPlan.Tile, sigma: Float) -> RenderInstance {
        let full = tile.rect
        let reduced = tile.reducedRect.map { SIMD4<Float>($0) } ?? full
        let src = op == .prefilter ? full : reduced
        let dst = op == .resolve ? full : reduced
        var result = RenderInstance(rect: dst, radii: src)
        guard op != .prefilter && op != .resolve else { return result }
        let axis = op == .directX || op == .reducedX ? 2 : 3
        let s = tile.reducedRect == nil ? sigma : atlasAdjustedSigma(sigma, full: full[axis], reduced: reduced[axis])
        let quad = makeBlurQuad(dst, src, sigma: s)
        result.fill = quad.taps0
        result.border = quad.taps1
        result.params = quad.taps2
        return result
    }

    private static func intersection(_ outer: SIMD4<UInt32>, clip: SIMD4<Float>,
                                     shift: SIMD2<Float>) -> SIMD4<UInt32> {
        func bound(_ x: Float, _ lo: UInt32, _ hi: UInt32) -> UInt32 {
            UInt32(min(Float(hi), max(Float(lo), x)))
        }
        let x = bound(floorf(clip.x + shift.x), outer.x, outer.x + outer.z)
        let y = bound(floorf(clip.y + shift.y), outer.y, outer.y + outer.w)
        return [x, y, bound(ceilf(clip.z + shift.x), x, outer.x + outer.z) - x,
                      bound(ceilf(clip.w + shift.y), y, outer.y + outer.w) - y]
    }

    private mutating func capture(_ tile: BlurAtlasPlan.Tile, page: Int,
                                  scopes: [LayerPlanScope], indices: [Int: Int],
                                  quads: [Int: Quad], source: [RenderInstance]) {
        let scope = scopes[tile.layerIndex]
        let shift = SIMD2(Float(tile.position.x) - scope.edges.x, Float(tile.position.y) - scope.edges.y)
        let size = plan.pages[page].size
        let whole = SIMD4<UInt32>(0, 0, size.x, size.y)
        let bounds = SIMD4(tile.position.x, tile.position.y, tile.size.x, tile.size.y)
        var clip = bounds
        var stack = [SIMD4<UInt32>]()
        var i = Int(scope.begin) + 1
        while i < Int(scope.end) {
            var instance = source[i]
            if let index = indices[i] {
                let child = scopes[index]
                if child.planned == .hidden {
                    i = Int(child.end) + 1
                } else if let nested = quads[index] {
                    var quad = nested.instance
                    quad.rect.x += shift.x
                    quad.rect.y += shift.y
                    if quad.radii.w != 0 { quad.radii.x += shift.x; quad.radii.y += shift.y }
                    for j in 0..<4 where abs(quad.clip[j]) < 1e6 { quad.clip[j] += shift[j & 1] }
                    command(.nested, page: page, source: nested.page, instance: quad, scissor: clip)
                    i = Int(child.end) + 1
                } else {
                    let childClip = Self.intersection(clip, clip: child.clip, shift: shift)
                    if childClip.z == 0 || childClip.w == 0 { i = Int(child.end) + 1; continue }
                    stack.append(clip)
                    clip = childClip
                    i += 1
                }
            } else if instance.params.y == KIND_LAYER_END {
                clip = stack.popLast() ?? bounds
                i += 1
            } else {
                instance.translate(dx: shift.x, dy: shift.y)
                let extent = instance.layerBoundsNonScope()
                let fits = clip == bounds && extent.x >= Float(bounds.x) && extent.y >= Float(bounds.y) &&
                    extent.z <= Float(bounds.x + bounds.z) && extent.w <= Float(bounds.y + bounds.w)
                command(.capture, page: page, instance: instance, scissor: fits ? whole : clip)
                i += 1
            }
        }
    }

    init(plan: BlurAtlasPlan, scopes: [LayerPlanScope], instances source: [RenderInstance],
         surfacePositions: [UInt32] = [], stamps: [LayerRenderReuse.Stamp] = []) {
        guard !plan.pages.isEmpty, source.count < Int.max / 16,
              UInt64(source.count) * 12 <= UInt64(UInt32.max),
              scopes.allSatisfy({ Int($0.end) < source.count }) else {
            self.plan = BlurAtlasPlan()
            return
        }
        self.plan = plan
        var indices = [Int: Int]()
        for (i, scope) in scopes.enumerated() { indices[Int(scope.begin)] = i }
        var quads = [Int: Quad]()
        for (page, packed) in plan.pages.enumerated() {
            command(.clear, page: page, instance: nil, scissor: [0, 0, packed.size.x, packed.size.y])
            if stamps.indices.contains(page) {
                // A clear has neither a source page nor a marker range.
                // These four unused words carry the complete page signature.
                let index = commands.count - 1, key = stamps[page]
                commands[index].key.z = UInt32(truncatingIfNeeded: key.x)
                commands[index].args.y = UInt32(truncatingIfNeeded: key.x >> 32)
                commands[index].args.z = UInt32(truncatingIfNeeded: key.y)
                commands[index].args.w = UInt32(truncatingIfNeeded: key.y >> 32)
            }
            for tile in packed.tiles {
                let scope = scopes[tile.layerIndex]
                let quad = Self.composite(scope, tile: tile)
                quads[tile.layerIndex] = Quad(page: page, index: tile.layerIndex, instance: quad)
                capture(tile, page: page, scopes: scopes, indices: indices, quads: quads, source: source)
            }
            for op in [Op.directX, .directY, .prefilter, .reducedX, .reducedY, .resolve] {
                let direct = op == .directX || op == .directY
                guard let work = direct ? packed.directExtent : packed.reducedExtent else { continue }
                let dim = op == .directY || op == .resolve ? packed.size : work
                for tile in packed.tiles where tile.tier == (direct ? .direct : .reduced) {
                    let work = Self.filter(op, tile: tile, sigma: scopes[tile.layerIndex].blur)
                    command(op, page: page, instance: work, scissor: [0, 0, dim.x, dim.y])
                }
            }
        }
        firstComposite = commands.count
        let insertions = Set(surfacePositions)
        for index in scopes.indices {
            guard let item = quads[index], plan.pages[item.page].depth == 0 else { continue }
            let scope = scopes[index]
            command(.composite, page: item.page, instance: item.instance, scissor: .zero,
                    begin: scope.begin, end: scope.end, join: !insertions.contains(scope.begin))
        }
    }
}


#if canImport(CRuneGL)
import CRuneGL
#endif

public struct BlurAtlasStats: Equatable, Sendable {
    public var pages = 0
    public var blurPasses = 0
    public var commands = 0

    public init() {}
}

extension OffscreenGPURenderer {
    public func blurAtlasStats() -> BlurAtlasStats {
        #if canImport(Metal)
        return metal.blurAtlasStats()
        #elseif canImport(CRuneOffscreenGL) && canImport(CRuneGL)
        var result = BlurAtlasStats()
        let stats = rune_gl_blur_atlas_stats(gl.handle)
        result.pages = Int(stats.pages)
        result.blurPasses = Int(stats.blur_passes)
        result.commands = Int(stats.commands)
        return result
        #else
        return BlurAtlasStats()
        #endif
    }
}

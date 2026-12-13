// crates/rune/src/memo/retention_cascade_tests.rs and runtime/paint/shape/stroke_fast_tests.rs
import Foundation
import Testing
@testable import Rune

private func sampleCubic(_ p0: Vec2, _ p1: Vec2, _ p2: Vec2, _ p3: Vec2) -> [Vec2] {
    var stroke: [Vec2] = []
    stroke.reserveCapacity(25)
    for sample in 0...24 {
        let t = Float(sample) / 24, u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        stroke.append(Vec2(a * p0.x + b * p1.x + c * p2.x + d * p3.x,
                           a * p0.y + b * p1.y + c * p2.y + d * p3.y))
    }
    return stroke
}

private func panShape(_ paths: Int, offset: Float, usePath: Bool = false) -> Shape {
    let style = StrokeStyle(cap: .butt, join: .miter)
    let base = Color(r: 0.1, g: 0.1, b: 0.1, a: 1)
    let start = Color(r: 0.05, g: 0.6, b: 1, a: 1)
    let end = Color(r: 0.8, g: 0.15, b: 0.7, a: 0.4)
    var shape = Shape.withCapacity(2 * paths)
    for index in 0..<paths {
        let ox = offset + Float(index % 20) * 36
        let oy = 10 + Float(index / 20) * 34
        let skew = sin(Float(index) * 0.37) * 4
        let p0 = Vec2(ox, oy + 14), p1 = Vec2(ox + 10, oy + skew)
        let p2 = Vec2(ox + 20, oy + 28 - skew), p3 = Vec2(ox + 30, oy + 14)
        let stroke: [Vec2]
        var ribbon: [Vec2] = []
        if usePath {
            let path = Path().moveTo(p0).cubicTo(p1, p2, p3)
            stroke = path.subpaths[0].points
            ribbon = [Vec2(ox, oy + 12), Vec2(ox + 15, oy + 12 + skew / 4), Vec2(ox + 30, oy + 12),
                      Vec2(ox + 30, oy + 16), Vec2(ox + 15, oy + 16 + skew / 4), Vec2(ox, oy + 16)]
        } else {
            stroke = sampleCubic(p0, p1, p2, p3)
            ribbon.reserveCapacity(2 * stroke.count)
            for p in stroke { ribbon.append(Vec2(p.x, p.y - 2)) }
            for p in stroke.reversed() { ribbon.append(Vec2(p.x, p.y + 2)) }
        }
        shape.appendOp(.strokeStyled(points: stroke, closed: false, width: 4, style: style, color: base))
        let gradient = ShapeGradient.linear(p0, p3, [(0, start), (1, end)])
        shape.appendOp(.fillGradient(points: ribbon, gradient: gradient))
    }
    return shape
}

@Suite("Panning gradient strokes")
struct StrokePanMemoryTests {
    @Test func filledAreaCountsEachOwnedTriangleIndexArray() {
        let points: [Vec2] = (0..<256).map { i in
            let angle = Float(i) * .pi / 128
            return Vec2(64 * cos(angle), 64 * sin(angle))
        }
        let area = Area(Path().polygon(points))
        let (vertices, faces) = area.triangles()
        #expect(faces.count > 128)
        var buffers = VisualFootprint()
        buffers.contours(area.contours)
        buffers.buffer(vertices)
        buffers.buffer(faces)
        for face in faces { buffers.buffer(face.indices) }
        #expect(area.retainedBytes >= buffers.bytes)
    }

    @Test func visualFootprintsIncludeOwnedGeometryAndCaches() {
        func bytes(_ node: El<Void>) -> Int { MemoFootprint.root(node).own }
        let bare = bytes(el())
        let small = panShape(10, offset: 0)
        let large = panShape(200, offset: 0)
        #expect(large.retainedBytes > 10 * small.retainedBytes)
        #expect(bytes(el().shape(small)) > bare)
        #expect(bytes(el().shape(large)) > 10 * bytes(el().shape(small)))
        let live = LiveShape(panShape(100, offset: 0))
        #expect(bytes(el().liveShape(live)) > bare + (32 << 10))

        var row = TerminalGridRow(text: "hello grid row", style: TextStyle(size: 13))
        row.overlayShape = panShape(40, offset: 0)
        let grid: El<Void> = terminalGrid(columns: 80, cellWidth: 8, cellHeight: 16, rows: [row])
        #expect(bytes(grid) > bare + (16 << 10))
        let repeated = TerminalGrid(columns: 80, cellWidth: 8, cellHeight: 16, rows: Array(repeating: row, count: 8))
        let unique = TerminalGrid(columns: 80, cellWidth: 8, cellHeight: 16, rows: [row])
        #expect(repeated.retainedBytes - unique.retainedBytes ==
                (repeated.rows.capacity - unique.rows.capacity) * MemoryLayout<TerminalGridRow>.stride)
    }

    @Test func gradientAndMaskStopsCountBeyondTheInlineFields() {
        func radial(_ count: Int) -> Int {
            let stops: [(Float, Color)] = (0..<count).map { (Float($0) / Float(count - 1), $0 % 2 == 0 ? .white : .black) }
            let node: El<Void> = el().radialGradient(center: Vec2(0.5, 0.5), radius: 12, stops: stops)
            return MemoFootprint.root(node).own
        }
        func mask(_ count: Int) -> Int {
            let stops: [(Float, Float)] = (0..<count).map { (Float($0) / Float(count - 1), Float($0 % 2)) }
            let node: El<Void> = el().maskLinear(0, stops)
            return MemoFootprint.root(node).own
        }
        #expect(radial(16) >= radial(2) + 14 * MemoryLayout<GradientStop>.stride)
        #expect(mask(16) >= mask(2) + 14 * MemoryLayout<(Float, Float)>.stride)
    }

    private let miter = StrokeStyle(cap: .butt, join: .miter)

    private func withinLimits(_ cache: StrokeMeshCache) -> Bool {
        cache.count <= 16 && cache.vertexCount <= 16_384 && cache.triangleCount <= 24_576 &&
            cache.heapBytes <= 1 << 20 && cache.maxEntryBytes <= 512 << 10
    }

    @Test func spareCapacitiesFallWithSmallerStrokesAndNeverExceedEntryLimit() {
        let cache = StrokeMeshCache()
        defer { cache.clear() }
        func wave(_ segments: Int, _ phase: Float) -> [Vec2] {
            (0...segments).map { i in
                let t = Float(i)
                return Vec2(4 + t * 0.75, 24 + sin(t * 0.04 + phase) * 14)
            }
        }
        for i in 0..<16 {
            _ = cache.expand(wave(1024, Float(i) * 0.23), closed: false, width: 4, style: miter)
            #expect(withinLimits(cache))
        }
        let peak = cache.heapBytes
        #expect(peak > 512 << 10)
        for i in 0..<20 {
            _ = cache.expand(wave(8, Float(i) * 0.31), closed: false, width: 4, style: miter)
            #expect(withinLimits(cache))
        }
        #expect(cache.heapBytes < peak / 4)
        cache.clear()
        #expect(cache.heapBytes == 0 && cache.scratchBytes == 0)

        // A recycled slot can exceed the per-entry ceiling even though
        // the new triangle count is over half its old capacity.
        var entry = StrokeMeshCache.Entry()
        let face = StrokeTriangle(([0, 1, 2], 0))
        entry.triangles.reserveCapacity(24_000)
        if MemoryLayout<Int>.size == 8 { #expect(entry.heapBytes > 512 << 10) }
        entry.assign(points: Array(repeating: .zero, count: 128), dash: [],
                     mesh: (Array(repeating: .zero, count: 256), Array(repeating: face, count: 12_500)))
        #expect(entry.heapBytes <= 512 << 10 && entry.triangles.count == 12_500)
    }

    @Test func noHitPansReleaseDeadMeshesButPureOriginPansKeepTheirWorkingSet() {
        let cache = StrokeMeshCache()
        defer { cache.clear() }
        let paths = (0..<200).map { index -> [Vec2] in
            let x = 16 + Float(index % 20) * 58, y = 16 + Float(index / 20) * 62
            let skew = sin(Float(index) * 0.37) * 6
            return sampleCubic(Vec2(x, y + 20), Vec2(x + 16, y + skew),
                               Vec2(x + 32, y + 40 - skew), Vec2(x + 48, y + 20))
        }
        for frame in 0..<120 {
            let dx = 10 + sin(Float(frame) * 0.2) * 40
            cache.beginFrame()
            for path in paths {
                let moved = path.map { Vec2($0.x + dx, $0.y) }
                _ = cache.expandTransformed(moved, scale: SIMD2(1, 1), quantize: true,
                                            closed: false, width: 4, style: miter)
                #expect(withinLimits(cache))
            }
            cache.endFrame()
            #expect(cache.count == 0 && cache.heapBytes == 0)
            #expect(cache.vertexCount == 0 && cache.triangleCount == 0)
            if frame % 30 == 29 {
                cache.trimUnused()
                #expect(cache.scratchBytes <= 512 << 10)
            }
        }
        for _ in 0..<24 {
            cache.beginFrame()
            for points in paths.prefix(8) {
                _ = cache.expandTransformed(points, scale: SIMD2(1, 1), quantize: true,
                                            closed: false, width: 4, style: miter)
            }
            cache.endFrame()
            #expect(cache.count == 8)
        }
        #expect(cache.hits == 23 * 8)
        for _ in 0..<15 { cache.beginFrame(); cache.endFrame() }
        #expect(cache.count == 8)
        cache.beginFrame()
        cache.endFrame()
        #expect(cache.count == 0 && cache.heapBytes == 0)
    }

    @Test func activeTrimKeepsRecentMeshesAndClearsGradientBuffers() {
        let cache = StrokeMeshCache()
        defer { cache.clear() }
        let paths = [[Vec2(0, 0), Vec2(10, 2)], [Vec2(0, 0), Vec2(2, 10)]]
        for n in 0...4 {
            cache.beginFrame()
            if n == 0 { _ = cache.expand(paths[0], closed: false, width: 4, style: miter) }
            _ = cache.expand(paths[1], closed: false, width: 4, style: miter)
            cache.endFrame()
            ShapeGradientScratch.withScratch { $0.cuts.reserveCapacity(256) }
            cache.trimUnused()
            ShapeGradientScratch.withScratch { scratch in #expect(scratch.cuts.capacity == 0) }
            #expect(cache.count == (n < 4 ? 2 : 1))
        }
    }

    @Test func runtimePanningWithoutRestBoundsBothCaches() {
        let runtime = Runtime(state: 0, viewport: Vec2(800, 400), pixelScale: 1) { frame, _ in
            let dx = 10 + sin(Float(frame) * 0.2) * 40
            return el().size(800, 400).fill(.black).child(
                el().size(800, 400).shape(panShape(200, offset: dx, usePath: true)))
        }
        let cache = runtime.strokeMeshCache
        for n in 0..<120 {
            runtime.update { frame, tx in frame = n; tx.instant() }
            let frame = runtime.renderFrame(at: Double(n) / 60)
            #expect(frame.instances.contains { $0.params.y == KIND_TRIANGLE })
            #expect(cache.count == 0 && cache.heapBytes == 0)
            #expect(cache.maxEntryBytes <= 512 << 10 && cache.scratchBytes <= 1 << 20)
            if n % 40 == 39 {
                runtime.trimUnused()
                #expect(cache.count == 0 && cache.heapBytes == 0)
            }
        }
        runtime.releaseHidden()
        #expect(cache.scratchBytes == 0 && StrokeExpansionScratch.retainedBytes == 0)
    }

    @Test func translucentGradientStillCompositesOverTheStroke() throws {
        let style = miter
        let runtime = Runtime(state: (), viewport: Vec2(160, 48), pixelScale: 1) { _, _ in
            let base = Color(r: 0.1, g: 0.1, b: 0.1, a: 1)
            let start = Color(r: 0.05, g: 0.6, b: 1, a: 1)
            let end = Color(r: 0.8, g: 0.15, b: 0.7, a: 0.4)
            let path = Path().moveTo(20, 24).cubicTo(Vec2(60, 24), Vec2(100, 24), Vec2(140, 24))
            let gradient = ShapeGradient.linear(Vec2(20, 24), Vec2(140, 24), [(0, start), (1, end)])
            let ribbon = [Vec2(20, 22), Vec2(140, 22), Vec2(140, 26), Vec2(20, 26)]
            let shape = Shape().strokePathStyled(path, width: 4, style: style, color: base)
                .fillGradient(ribbon, gradient: gradient)
            return el().size(160, 48).fill(.black).child(el().size(160, 48).shape(shape))
        }
        let frame = runtime.renderFrame(at: 0)
        var target = CpuBootTarget(width: 160, height: 48)
        _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &target, threads: 1)
        func sample(_ x: Int) -> (r: Int, g: Int, b: Int) {
            let i = 24 * target.stride + x * 4
            return (Int(target.pixels[i + 2]), Int(target.pixels[i + 1]), Int(target.pixels[i]))
        }
        let a = sample(24), b = sample(136)
        #expect(a.b > 200 && a.g > 100 && a.b > a.r + 100)
        #expect(b.r > b.g + 25 && b.b > b.g + 20 && b.r < 220)
        #expect(b.r > a.r + 20 && a.b > b.b + 30)
    }

    @Test func bytePressureEvictsUnmountedShapesBeforeTheGracePeriod() {
        let cache = MemoCache()
        for frame in 0..<120 {
            let key = "pan-frame-\(frame)"
            let pass = cache.advancePass()
            let offset: Float = 10 + sin(Float(frame) * 0.2) * 40
            let result = cache.getOrBuild(id: key, deps: 0) { () -> El<Void> in
                el().shape(panShape(200, offset: offset))
            }
            #expect(!result.hit)
            cache.keepSince(pass)
            #expect(cache.coldBytes <= MemoRetention.byteLimit)
        }
        #expect(cache.len < 120)
        #expect(cache.getOrBuild(id: "pan-frame-119", deps: 0) { () -> El<Void> in el() }.hit)
        #expect(!cache.getOrBuild(id: "pan-frame-0", deps: 0) { () -> El<Void> in el() }.hit)
    }
}

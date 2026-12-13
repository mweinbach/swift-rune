import Foundation
import Testing
@testable import Rune

@Suite("Retained CPU layer bitmaps")
struct CpuLayerCacheTests {
    private typealias Quad = SIMD4<Float>
    private let red: Quad = [1, 0, 0, 1]
    private let green: Quad = [0, 1, 0, 1]
    private let blue: Quad = [0, 0, 1, 1]

    private func rect(_ r: Quad, _ fill: Quad) -> RenderInstance {
        RenderInstance(rect: r, fill: fill, params: [0, KIND_RECT, 0, 1], clip: NO_CLIP)
    }

    private func scope(_ node: UInt64, _ signature: UInt64, _ r: Quad, clip: Quad = NO_CLIP,
                       spec: LayerSpec = .init(), _ children: [RenderInstance]) -> [RenderInstance] {
        var marker = RenderInstance.beginLayer(bounds: r, clip: clip, spec: spec)
        marker.params.w = 1
        marker.radii = packU64ToFloat4(node)
        marker.uv = packU64ToFloat4(signature)
        return [marker] + children + [.endLayer()]
    }

    private func check(_ target: CpuBootTarget, against scene: CpuBootScene,
                       tolerance: Int = 0, sourceLocation: SourceLocation = #_sourceLocation) throws {
        var reference = CpuBootTarget(width: scene.size.0, height: scene.size.1)
        _ = try CpuBoot.paint(scene, into: &reference, threads: 1)
        let worst = zip(reference.pixels, target.pixels).reduce(0) {
            max($0, abs(Int($1.0) - Int($1.1)))
        }
        #expect(worst <= tolerance, sourceLocation: sourceLocation)
    }

    private func pixel(_ target: CpuBootTarget, _ x: Int, _ y: Int) -> [UInt8] {
        let start = y * target.stride + x * 4
        return Array(target.pixels[start..<(start + 4)])
    }

    @MainActor
    @Test("A live pan can elide opaque and translucent cards and preserve every pixel")
    func liveOffset() throws {
        for opaque in [false, true] {
            for publish in [false, true] {
                let pan = Live<Vec2>(Vec2(0, 0))
                func makeRuntime() -> Runtime<Live<Vec2>> {
                    Runtime(state: pan, viewport: Vec2(128, 96), pixelScale: 1) { s, _ in
                        el().size(128, 96).bg(.black).p(8).child(
                            el().size(64, 48).liveOffset(s.binding).child(
                                col().size(48, 32).p(4).gap(2)
                                    .bg(Color(r: 0.12, g: 0.28, b: 0.65, a: opaque ? 1 : 0.6)).cache()
                                    .child(el().size(30, 10).bg(Color(r: 0.9, g: 0.2, b: 0.15, a: 1)))
                                    .child(el().size(20, 10).bg(Color(r: 0.1, g: 0.85, b: 0.35, a: 0.5)))
                            )
                        )
                    }
                }
                let runtime = makeRuntime(), reference = makeRuntime()
                runtime.srgbBlend = true
                reference.srgbBlend = true
                let painter = CpuPainter(threads: 2)
                var target = CpuBootTarget(width: 128, height: 96)
                if publish { painter.registerTracker(runtime.residentCacheTracker) }
                for index in 0...3 {
                    pan.set(Vec2(Float(index * 11), Float(index * 5)))
                    let time = Double(index) / 60
                    let frame = runtime.renderFrame(at: time)
                    let scene = CpuBootScene(frame: frame)
                    _ = try painter.paint(scene, into: &target)
                    try check(target, against: CpuBootScene(frame: reference.renderFrame(at: time)))
                    #expect(frame.elidedLayers.isEmpty == (!publish || index == 0))
                }
                let stats = painter.layerCacheStats()
                #expect(stats.entries == 1 && stats.misses == 1 && stats.hits == 3)
                #expect(stats.rasterizedPrimitives == 3)
                painter.registerTracker(nil)
                #expect(runtime.residentCacheTracker.isEmpty)
                #expect(runtime.renderFrame(at: 1).elidedLayers.isEmpty)
            }
        }
    }

    @Test("Partially visible cards retain their entire unclipped subtree while panning")
    func clippedPan() throws {
        let painter = CpuPainter(threads: 2)
        var target = CpuBootTarget(width: 128, height: 64)
        for (index, origin) in [-32, -16, 0, 12, 80, 108].enumerated() {
            let x = Float(origin)
            let r: Quad = [x, 8, 48, 32]
            let clip: Quad = [4, 12, 122, 36]
            let children = [rect(r, red), rect([x, 8, 12, 32], green), rect([x + 36, 8, 12, 32], blue)]
            let complete = CpuBootScene(instances: scope(43, 8, r, clip: clip, children), size: (128, 64))
            let elided = CpuBootScene(instances: scope(43, 8, r, clip: clip, []), size: (128, 64))
            _ = try painter.paint(index == 0 ? complete : elided, into: &target)
            try check(target, against: complete)
        }
        #expect(painter.layerCacheStats().hits == 5)
        #expect(painter.layerCacheStats().rasterizedPrimitives == 3)
    }

    @Test("Scale and alpha apply to the bitmap, then an extreme full redraw replaces it")
    func scaleAndOpacity() throws {
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 128, height: 96)
        let r: Quad = [2, 2, 12, 8]
        let first = scope(44, 8, r, [rect(r, red), rect([8, 2, 6, 8], green)])
        _ = try painter.paint(CpuBootScene(instances: first, size: (128, 96)), into: &target)
        let scaled = scope(44, 8, [6, 6, 24, 16], clip: [8, 8, 28, 20], spec: .init(opacity: 0.5), [])
        _ = try painter.paint(CpuBootScene(instances: scaled, size: (128, 96)), into: &target)
        #expect(pixel(target, 7, 10) == [0, 0, 0, 255])
        #expect(pixel(target, 10, 10) == [0, 0, 128, 255])
        #expect(pixel(target, 23, 10) == [0, 128, 0, 255])
        let boundary = pixel(target, 17, 10)
        #expect(boundary[2] > boundary[1] && boundary[1] > 0)
        let large: Quad = [4, 4, 84, 56]
        let full = CpuBootScene(instances: scope(44, 8, large, [rect(large, red), rect([46, 4, 42, 56], green)]),
                                size: (128, 96))
        _ = try painter.paint(full, into: &target)
        try check(target, against: full)
        let stats = painter.layerCacheStats()
        #expect(stats.entries == 1 && stats.misses == 2 && stats.hits == 1)
        #expect(stats.bytes == 84 * 56 * 4 && stats.rasterizedPrimitives == 4)
    }

    @Test("A sibling recolor inside the same tile reuses the bitmap until the signature changes")
    func recolor() throws {
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 64, height: 64)
        let r: Quad = [2, 4, 32, 24]
        for i in 0...3 {
            let cached = scope(2, i < 2 ? 12 : 13, r, [rect(r, i < 2 ? red : green)])
            let sibling = rect([24, 12, 16, 16], i.isMultiple(of: 2) ? blue : red)
            let scene = CpuBootScene(instances: cached + [sibling], size: (64, 64))
            let painted = try painter.paint(scene, into: &target)
            #expect(painted.dirtyTiles > 0)
            try check(target, against: scene)
        }
        var resident: [UInt64: UInt64] = [:]
        painter.syncResidentCaches(into: &resident)
        #expect(resident == [2: 13])
        #expect(painter.layerCacheStats().rasterizedPrimitives == 2)
    }

    @Test("Visible and elided layers outrank a miss even when they occur later in the frame")
    func warmBudget() throws {
        let painter = CpuPainter(threads: 1)
        painter.setCacheBudget(8192)
        let tracker = ResidentLayerTracker()
        painter.registerTracker(tracker)
        var target = CpuBootTarget(width: 128, height: 64)
        let ra: Quad = [0, 0, 32, 32], rb: Quad = [32, 0, 32, 32], rc: Quad = [64, 0, 48, 32]
        let a = scope(1, 1, ra, [rect(ra, red)]), b = scope(2, 1, rb, [rect(rb, green)])
        let c = scope(3, 1, rc, [rect(rc, blue)])
        _ = try painter.paint(CpuBootScene(instances: a + b, size: (128, 64)), into: &target)
        let changed = c + scope(1, 1, ra, [])
        _ = try painter.paint(CpuBootScene(instances: changed, size: (128, 64)), into: &target)
        try check(target, against: CpuBootScene(instances: c + a, size: (128, 64)))
        #expect(tracker.isResident(nodeId: 1, signature: 1))
        #expect(tracker.isResident(nodeId: 2, signature: 1))
        #expect(!tracker.isResident(nodeId: 3, signature: 1))
        #expect(painter.layerCacheStats().evictions == 0)
        #expect(!painter.giveBack())
        #expect(tracker.count == 1)
        #expect(painter.giveBack(all: true))
        #expect(tracker.isEmpty)
        _ = try painter.paint(CpuBootScene(instances: c, size: (128, 64)), into: &target)
        #expect(tracker.isResident(nodeId: 3, signature: 1))
        #expect(painter.layerCacheStats().bytes == 6144)
        painter.setCacheBudget(1024)
        #expect(tracker.isEmpty && painter.layerCacheStats().bytes == 0)
    }

    @Test("The least recently used bitmap is evicted first and a four-frame grace period retains warm layers")
    func trimAndLRU() throws {
        let painter = CpuPainter(threads: 1)
        painter.setCacheBudget(8192)
        var target = CpuBootTarget(width: 128, height: 64)
        func paint(_ instances: [RenderInstance]) throws {
            let scene = CpuBootScene(instances: instances, size: (128, 64))
            _ = try painter.paint(scene, into: &target)
            try check(target, against: scene)
        }
        let big: Quad = [0, 0, 64, 64]
        try paint(scope(99, 1, big, [rect(big, blue)]))
        #expect(painter.layerCacheStats().bytes == 0)
        func card(_ node: UInt64, _ x: Float, _ color: Quad) -> [RenderInstance] {
            let r: Quad = [x, 0, 32, 32]
            return scope(node, 1, r, [rect(r, color)])
        }
        let a = card(1, 0, red), b = card(2, 32, green), c = card(3, 64, blue)
        for frame in [a, b, a, c, a + b + c] {
            try paint(frame)
            #expect(painter.layerCacheStats().bytes <= 8192)
        }
        var resident: [UInt64: UInt64] = [:]
        painter.syncResidentCaches(into: &resident)
        #expect(resident == [1: 1, 3: 1])
        for index in 1...4 {
            try paint(card(1, Float(index), red))
            painter.trimUnused()
            #expect(painter.layerCacheStats().entries == (index == 4 ? 1 : 2))
        }
        painter.syncResidentCaches(into: &resident)
        #expect(resident == [1: 1])
    }

    @Test("Rounded parent compositing preserves plus-lighter, and changed image texels replace the bitmap")
    func parentAndImages() throws {
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 64, height: 64)
        let r: Quad = [8, 8, 32, 32]
        let image = RenderInstance(rect: r, fill: .init(repeating: 1), params: [0, KIND_IMAGE, 0, 1],
                                   uv: [0, 0, 1, 1], clip: NO_CLIP)
        let parent = RenderInstance.beginLayer(bounds: r, clip: [8, 8, 40, 40],
                                                spec: .init(opacity: 0.75, blend: .plusLighter, clipRadius: 12))
        let content = [parent] + scope(10, 101, r, [image]) + [.endLayer()]
        for texel: [UInt8] in [[255, 0, 0, 255], [0, 255, 0, 255]] {
            let atlas = CpuBootImage(width: 1, height: 1, data: texel, dirty: (0, 1))
            let scene = CpuBootScene(instances: content, images: [atlas], size: (64, 64), clear: [0, 0, 0.4, 1])
            _ = try painter.paint(scene, into: &target)
            try check(target, against: scene)
        }
        #expect(painter.layerCacheStats().misses == 2)
        #expect(painter.layerCacheStats().entries == 1)
    }

    @Test("An elided scope stays visible through atlas churn, degradation, and fade-stop changes")
    func elidedData() throws {
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 64, height: 64)
        let image = RenderInstance(rect: [8, 8, 16, 24], fill: .init(repeating: 1), params: [0, KIND_IMAGE, 0, 1],
                                   uv: [0, 0, 1, 1], clip: NO_CLIP)
        let children = [image, rect([24, 8, 16, 24], green)]
        for step in 0...4 {
            let atlas = CpuBootImage(width: 1, height: 1, data: [255, 0, 0, 255], dirty: (0, 1))
            let x = 8 + 4 * step
            let items = scope(50, 9001, [Float(x), 8, 32, 24], step == 0 ? children : [])
            let scene = CpuBootScene(instances: items, images: [atlas], size: (64, 64), atlasResets: step,
                                     fadeStops: [0.1 * Float(step), 1]).degraded(step == 2 || step == 3)
            _ = try painter.paint(scene, into: &target)
            #expect(pixel(target, x + 4, 12) == [0, 0, 255, 255])
            #expect(pixel(target, x + 24, 12) == [0, 255, 0, 255])
            #expect(painter.layerCacheStats().hits == UInt64(step))
        }
        #expect(painter.layerCacheStats().misses == 1)
    }

    @Test("Cached pans of dense canvases skip binning and rasterizing 10,000 children")
    func denseContent() throws {
        let painter = CpuPainter(threads: 2)
        var target = CpuBootTarget(width: 128, height: 128)
        var cells: [RenderInstance] = []
        for n in 0..<10_000 {
            cells.append(rect([Float(n % 100), Float(n / 100), 1, 1], n.isMultiple(of: 2) ? blue : red))
        }
        for n in 0...4 {
            let size = Float(100 + 2 * n)
            let layer = scope(123, 5, [Float(n), Float(n), size, size], n == 0 ? cells : [])
            let painted = try painter.paint(CpuBootScene(instances: layer, size: (128, 128)), into: &target)
            #expect(painted.report.binned <= painted.tiles * 2)
            #expect(painter.layerCacheStats().rasterizedPrimitives == 10_000)
            #expect(pixel(target, n, n) == [255, 0, 0, 255])
        }
        #expect(painter.layerCacheStats().hits == 4)
    }

    @Test("Degraded modifiers and backdrop reads cannot publish cached subtrees")
    func noDegradedEntries() throws {
        let painter = CpuPainter(threads: 1)
        var target = CpuBootTarget(width: 64, height: 64)
        let r: Quad = [8, 8, 32, 32]
        let blur = RenderInstance(rect: r, fill: .init(repeating: 0.5), params: [6, KIND_BACKDROP_BLUR, 0, 1],
                                  clip: NO_CLIP)
        var turned = scope(3, 1, r, [rect(r, blue)])
        turned[0] = turned[0].turned(angle: 0.4, pivot: [24, 24])
        let nested = RenderInstance.beginLayer(bounds: r, clip: NO_CLIP, spec: .init(blur: 2))
        let degraded = [
            scope(1, 1, r, [rect(r, red), blur]),
            scope(2, 1, r, spec: .init(blur: 4), [rect(r, green)]),
            turned,
            scope(4, 1, r, [nested, rect(r, red), .endLayer()])
        ]
        for instances in degraded {
            _ = try painter.paint(CpuBootScene(instances: instances, size: (64, 64)).degraded(), into: &target)
            #expect(painter.layerCacheStats().entries == 0)
        }
    }

    @MainActor
    @Test("Quarter-turn ancestors keep CPU scope contents in the prerendered subscene")
    func turnedAncestor() throws {
        let angle = Live<Float>(0)
        let runtime = Runtime(state: angle, viewport: Vec2(96, 96), pixelScale: 1) { angle, _ in
            el().size(96, 96).bg(.black).p(24).child(
                el().size(48, 48).liveRotation(angle).child(
                    el().size(48, 48).cache().bg(Color(r: 0.9, g: 0.2, b: 0.1, a: 1))
                )
            )
        }
        runtime.srgbBlend = true
        let painter = CpuPainter(threads: 1)
        painter.registerTracker(runtime.residentCacheTracker)
        var target = CpuBootTarget(width: 96, height: 96)
        for step in 0...1 {
            angle.set(Float(step) * .pi / 2)
            let frame = runtime.renderFrame(at: Double(step) / 60)
            let scene = CpuBootScene(frame: frame)
            #expect(scene.needsGpu() == nil)
            _ = try painter.paint(scene, into: &target)
            #expect(painter.layerCacheStats().entries == 1)
            #expect(frame.elidedLayers.isEmpty)
            #expect(pixel(target, 48, 48)[2] > 200)
        }
    }

    @Test("A device taking over a residency tracker cannot be cleared by the old CPU owner")
    func ownership() throws {
        let tracker = ResidentLayerTracker()
        let painter = CpuPainter(threads: 1)
        painter.registerTracker(tracker)
        #expect(!tracker.supportsNestedElision)
        var target = CpuBootTarget(width: 64, height: 64)
        let r: Quad = [8, 8, 32, 32]
        let cached = scope(77, 88, r, [rect(r, red)])
        _ = try painter.paint(CpuBootScene(instances: cached, size: (64, 64)), into: &target)
        #expect(tracker.isResident(nodeId: 77, signature: 88))
        let gpu = NSObject()
        #expect(tracker.acquire(for: gpu))
        #expect(tracker.supportsNestedElision && tracker.isEmpty)
        tracker.publish([77: 89], from: gpu)
        painter.registerTracker(nil)
        #expect(tracker.isResident(nodeId: 77, signature: 89))
        painter.registerTracker(tracker)
        #expect(tracker.isEmpty && !tracker.supportsNestedElision)
        tracker.release(gpu)
        #expect(!tracker.supportsNestedElision)
    }

    @MainActor
    @Test("Web CPU and GPU take turns owning the cache without sampling each other's layers")
    func webHandover() throws {
        let pan = Live<Vec2>(Vec2(0, 0))
        let spec = AppSpec(size: Vec2(128, 96), state: pan) { s, _ in
            el().size(128, 96).child(el().size(80, 60).liveOffset(s.binding)
                .child(el().size(48, 32).cache().bg(.white).child(el().size(20, 20).bg(.black))))
        }
        let host = WebAppHost(spec: spec)
        host.runtime.srgbBlend = true
        let session = WebBrowserSession(host)
        _ = try #require(try session.cpuFrame(at: 0, force: true))
        let tracker = host.runtime.residentCacheTracker
        #expect(tracker.count == 1 && !tracker.supportsNestedElision)
        pan.set(Vec2(16, 8))
        let cpu = try #require(try session.cpuFrame(at: 0.016, force: true))
        #expect(!cpu.blockedOnGPU && !cpu.rects.isEmpty)
        let gpu = try #require(try session.renderFrame(at: 0.032, force: true))
        #expect(gpu.elidedLayers.isEmpty)
        #expect(gpu.instances.filter { $0.params.y == KIND_RECT }.count == 2)
        #expect(tracker.isEmpty && tracker.supportsNestedElision)
        let marker = try #require(gpu.instances.first { $0.params.y == KIND_LAYER && $0.params.w == 1 })
        let node = unpackFloat4ToU64(marker.radii), signature = unpackFloat4ToU64(marker.uv)
        session.publishCachedLayers([node: signature])
        session.requestPaint()
        let hit = try #require(try session.renderFrame(at: 0.048, force: false))
        #expect(hit.elidedLayers.count == 1)
        let cpuAgain = try #require(try session.cpuFrame(at: 0.064, force: true))
        #expect(!cpuAgain.blockedOnGPU)
        #expect(tracker.count == 1 && !tracker.supportsNestedElision)
        session.resetRenderer()
        #expect(tracker.isEmpty && tracker.supportsNestedElision)
    }

    @MainActor
    @Test("Headless frame and subtree captures never consume an empty window cache marker")
    func captureHandover() throws {
        final class Answer: @unchecked Sendable {
            let lock = NSLock()
            private var bytes: [UInt8]?
            func store(_ result: Result<FramePixels, CaptureError>) {
                lock.withLock { bytes = try? result.get().rgba }
            }
            func read() -> [UInt8]? { lock.withLock { bytes } }
        }
        let runtime = Runtime<Void>(state: (), viewport: Vec2(64, 64), pixelScale: 1) { _, _ in
            el().size(64, 64).bg(.black).child(
                el().key("card").size(40, 32).bg(.white).cache().child(el().size(12, 8).bg(.black)))
        }
        runtime.srgbBlend = true
        let painter = CpuPainter(threads: 2)
        painter.registerTracker(runtime.residentCacheTracker)
        var window = CpuBootTarget(width: 64, height: 64)
        let scene = CpuBootScene(frame: runtime.renderFrame(at: 0))
        _ = try painter.paint(scene, into: &window)
        let expected = window.toRGBA8Tight()
        #expect(runtime.renderFrame(at: 0.016).elidedLayers.count == 1)
        let before = painter.layerCacheStats()
        let isolated = try painter.captureSubtree(runtime, key: "card").get()
        #expect(isolated.size.0 == 40 && isolated.size.1 == 32)
        #expect(painter.layerCacheStats() == before)
        let unchanged = try painter.paint(scene, into: &window)
        #expect(unchanged.dirtyTiles == 0)
        let answer = Answer()
        runtime.captureRawFrame(nil) { answer.store($0) }
        let expanded = runtime.renderFrame(at: 0.032)
        #expect(expanded.elidedLayers.isEmpty)
        let pixels = try #require(answer.read())
        let identical = pixels == expected
        #expect(identical)
        #expect(runtime.renderFrame(at: 0.048).elidedLayers.count == 1)
    }

}

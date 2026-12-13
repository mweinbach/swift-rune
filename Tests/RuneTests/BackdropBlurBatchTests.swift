import Testing
@testable import Rune

@MainActor
@Suite("Packed backdrop pyramids")
struct BackdropBlurBatchTests {
    typealias Schedule = BackdropBlurSchedule

    private func blur(_ rect: SIMD4<Float>, _ sigma: Float) -> RenderInstance {
        RenderInstance(rect: rect, fill: SIMD4(0, 0, 0, 1), params: SIMD4(sigma, KIND_BACKDROP_BLUR, 0, 1))
    }

    private func scene(_ items: [RenderInstance], width: Int = 320, height: Int = 240) -> RenderFrame {
        RenderFrame(width: width, height: height, instances: items)
    }

    @Test func energyAndCapacityStayBoundedAtTheEndsOfTheRange() {
        let hot = SIMD4<Float>(6, -0.25, 0.125, 0.5)
        var taps = Array(repeating: hot, count: 13)
        #expect(Schedule.jimenezDown13(taps) == hot)
        for i in taps.indices where ![3, 4, 8, 9].contains(i) { taps[i] = .zero }
        #expect(Schedule.jimenezDown13(taps) == hot * 0.5)
        let capacity = Schedule.targetCapacity(current: MAX_BACKDROP_BLURS, count: .max, maxBufferSize: .max)
        let stride = UInt64(Schedule.slotsPerRecord) * Schedule.slotBytes
        #expect(capacity == Int(UInt64(UInt32.max) / stride))
        #expect(Schedule.targetCapacity(current: MAX_BACKDROP_BLURS, count: 10, maxBufferSize: 4096) == MAX_BACKDROP_BLURS)
    }

    @Test func shiftedCopiesClampToBothAttachments() throws {
        func copy(_ edges: SIMD4<Float>) -> Schedule.CopyRect? {
            Schedule.clampCopyRect(edges, origin: SIMD2(-10, -5), source: SIMD2(100, 100),
                                   copyOrigin: .zero, copySize: SIMD2(80, 80))
        }
        let a = try #require(copy(SIMD4(0, 0, 40, 30)))
        let b = try #require(copy(SIMD4(50, 40, 90, 90)))
        let combined = a.union(b)
        #expect(combined.source == SIMD2(10, 5) && combined.destination == .zero)
        #expect(combined.size == SIMD2(80, 80) && combined.area == 6400)
        #expect(combined.packedOffset == 0x8005_800a)
        #expect(copy(SIMD4(200, 200, 220, 220)) == nil)
    }

    @Test func regionRejectsInvalidSamplesAndBoundsTheFilterRadius() throws {
        let viewport: (UInt32, UInt32) = (1080, 2424)
        func plan(_ r: SIMD4<Float>, _ s: Float) -> Schedule.Plan? {
            Schedule.planRegion(blur(r, s), viewport: viewport)
        }
        for s: Float in [-5, 0] {
            let p = try #require(plan(SIMD4(100, 100, 40, 20), s))
            #expect(p.region == SIMD4(98, 98, 142, 122))
        }
        let tiny = try #require(plan(SIMD4(0, 0, 1, 1), 2))
        #expect(tiny.origin == .zero && tiny.size == SIMD2(64, 64))
        let huge = try #require(plan(SIMD4(400, 400, 200, 200), 10000))
        #expect(huge.levels == 6 && huge.share == 1)
        #expect(huge.region == SIMD4(0, 0, 1070.6, 1070.6))
        #expect(plan(SIMD4(2000, 2000, 20, 20), 4) == nil)
        #expect(plan(SIMD4(10, 10, 20, 20), .nan) == nil)
        for i in 0..<4 {
            var bad = SIMD4<Float>(10, 10, 20, 20)
            bad[i] = i == 3 ? .infinity : .nan
            #expect(plan(bad, 4) == nil)
        }
    }

    @Test func packedScissorsStayInsideEveryMipAndMaxMembersSplit() throws {
        var items: [RenderInstance] = []
        for i in 0..<37 {
            let r = SIMD4<Float>(Float(i % 8) * 400, Float(i / 8) * 400, 20, 20)
            items.append(blur(r, Float(i % 9 + 2)))
        }
        let layout = BackdropBlurPacking(scene(items, width: 4000, height: 4000), maxDimension: 4096)
        #expect(layout.groups.map { $0.members.count } == [32, 5])
        for batch in layout.groups {
            var prior: [SIMD4<UInt32>] = []
            for (index, tile) in zip(batch.members, batch.tiles) {
                let p = layout.inputs[index].plan
                let a = tile.tileOrigin, b = a &+ tile.tileSize
                #expect(b.x <= batch.totalSize.x && b.y <= batch.totalSize.y)
                #expect(prior.allSatisfy { $0.z <= a.x || $0.w <= a.y || $0.x >= b.x || $0.y >= b.y })
                prior.append(SIMD4(a.x, a.y, b.x, b.y))
                for mip in 0...p.levels {
                    let r = Schedule.tileLevelScissor(region: p.region, tile: tile, pyramid: layout.size,
                                                      batched: true, mip: mip)
                    #expect(r.z > 0 && r.w > 0)
                    #expect(r.x >= a.x >> mip && r.x + r.z <= b.x >> mip)
                    #expect(r.y >= a.y >> mip && r.y + r.w <= b.y >> mip)
                }
            }
        }
        let two = Array(layout.inputs.prefix(2))
        let forced = Schedule.planBatches(two, instances: items, allowBatching: true, maxDimension: 64, maxArea: 4096)
        #expect(forced.count == 2)
    }

    @Test func barriersAndInterveningWritesUseOnlyTheSourceReadRegion() throws {
        let first = blur(SIMD4(20, 20, 20, 20), 6)
        let second = blur(SIMD4(68, 20, 20, 20), 6)
        let layer = RenderInstance(params: SIMD4(0, KIND_LAYER, 0, 1))
        let end = RenderInstance(params: SIMD4(0, KIND_LAYER_END, 0, 1))
        let items = [first, layer, end, second]
        let packing = BackdropBlurPacking(scene(items), maxDimension: 4096)
        #expect(packing.groups.count == 2)
        let inputs = packing.inputs
        func groups(_ operation: Schedule.LayerStep?, surface: Bool = false) -> Int {
            Schedule.planBatches(inputs, instances: items, surfaces: surface ? [2] : [],
                                 allowBatching: true, maxDimension: 4096, maxArea: 4096 * 4096,
                                 layerAt: { _ in operation }).count
        }
        #expect(groups(.skip(end: 2)) == 1)
        #expect(groups(.inline) == 1)
        #expect(groups(.skip(end: 2), surface: true) == 2)
        #expect(groups(.composite(end: 2, bounds: SIMD4(200, 40, 250, 90))) == 1)
        #expect(groups(.composite(end: 2, bounds: SIMD4(50, 40, 60, 45))) == 2)
        let effect = RenderInstance(params: SIMD4(0, KIND_EFFECT, 0, 1))
        #expect(BackdropBlurPacking(scene([first, effect, second]), maxDimension: 4096).groups.count == 2)
        let outside = blur(SIMD4(-40, 20, 60, 40), 6)
        #expect(!Schedule.compositeWithinViewport(outside, layerOrigin: SIMD2(-100, 0),
                                                 layerSize: SIMD2(500, 300), viewport: (400, 300)))
    }

    @Test func hysteresisCapsMixedAspectAndRetainsNearbyPillCounts() {
        func size(_ n: Int) -> SIMD2<UInt32> {
            let pills = (0..<n).map { i in
                blur(SIMD4(Float(i % 5) * 60, Float(i / 5) * 60, 20, 20), 1.5)
            }
            return BackdropBlurPacking(scene(pills, height: 320), maxDimension: 4096).size
        }
        let a = size(17), b = size(16)
        #expect(a != b)
        let cap = Schedule.pyramidCap(need: b, maxDimension: 4096)
        #expect(Schedule.pyramidTargetSize(have: a, need: b, cap: cap) == a)
        let tall = SIMD2<UInt32>(64, 4096)
        #expect(Schedule.pyramidTargetSize(have: SIMD2(4096, 64), need: tall, cap: cap) == tall)
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test func gpuMatchesIndependentBlurResolvesInBothBlendSpaces() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let packed = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                           bundledShaderAssets: true, shaderSource: PortableGLRenderer.bundledShader)
        defer { packed.close() }
        let single = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES,
                                           shaderSource: PortableGLRenderer.bundledShader)
        defer { single.close() }
        func read(_ items: [RenderInstance], _ srgb: Bool, batches: UInt32, passes: UInt32) throws -> [UInt8] {
            var frame = scene(items)
            frame.srgbBlend = srgb
            let a = try context.withFramebuffer(width: 320, height: 240) { try packed.draw(frame) }
            let b = try context.withFramebuffer(width: 320, height: 240) { try single.draw(frame) }
            let stats = packed.backdropStats
            #expect(stats.batches == batches && stats.passes == passes)
            #expect(stats.epoch != 0 && stats.composites > 0)
            #expect(a.rgba.count == b.rgba.count)
            let largest = zip(a.rgba, b.rgba).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
            #expect(largest <= 1)
            return a.rgba
        }

        let black = RenderInstance(rect: SIMD4(0, 0, 160, 120), fill: SIMD4(0, 0, 0, 1))
        let white = RenderInstance(rect: SIMD4(160, 120, 160, 120), fill: SIMD4(repeating: 1))
        let red = RenderInstance(rect: SIMD4(0, 120, 40, 120), fill: SIMD4(1, 0, 0, 1))
        let blue = RenderInstance(rect: SIMD4(40, 120, 120, 120), fill: SIMD4(0, 0, 1, 1))
        let a = blur(SIMD4(0, 0, 60, 40), 8)
        let b = blur(SIMD4(240, 190, 80, 50), 14)
        let c = blur(SIMD4(20, 180, 40, 40), 4)
        let bg = [black, white, red, blue]
        for srgb in [false, true] {
            let bytes = try read(bg + [a, b, c], srgb, batches: 1, passes: 7)
            #expect(packed.backdropStats.composites == 3)
            for (x, y) in [(245, 195), (319, 239), (319, 195), (245, 239)] {
                let i = (y * 320 + x) * 4
                #expect(bytes[i..<(i + 3)].allSatisfy { $0 >= 254 })
            }
            #expect(bytes[0] <= 1)
            let mid = (200 * 320 + 40) * 4
            #expect(bytes[mid] > 30 && bytes[mid + 2] > 30)

            var clipped = a
            clipped.clip = .zero
            let visible = try read(bg + [clipped, c], srgb, batches: 1, passes: 5)
            #expect(visible[mid] > 30 && visible[mid + 2] > 30)
            let green = RenderInstance(rect: SIMD4(180, 80, 60, 60), fill: SIMD4(0, 1, 0, 1))
            let over = blur(green.rect, 6)
            let ordered = try read([a, green, over], srgb, batches: 2, passes: 10)
            #expect(ordered[(110 * 320 + 210) * 4 + 1] > 200)
            _ = try read(bg + [c, c], srgb, batches: 2, passes: 6)
        }
    }
    #endif
}

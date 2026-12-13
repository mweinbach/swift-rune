import RuneMotion
import RuneRef
import Testing
@testable import Rune

@MainActor
struct ScrollFadeStripTests {
    private let red = Color(r: 1, g: 0, b: 0, a: 1)
    private let green = Color(r: 0, g: 1, b: 0, a: 1)
    private let blue = Color(r: 0, g: 0, b: 1, a: 1)

    private func list(blur: Bool, nested: Bool = false) -> Runtime<Void> {
        let (red, green, blue) = (self.red, self.green, self.blue)
        var fade = ScrollFade.strength(48).stops([(0.25, 0), (0.5, 0.26), (0.75, 0.74)]).withEnd(.strength(16))
        if blur { fade = fade.blur(7.7) }
        let ramp = fade
        let runtime = Runtime(state: (), viewport: Vec2(200, 300), pixelScale: 1) { _, _ in
            var group: El<Void> = col().wFull().shrink(0)
            if !nested { group = group.key("vp").size(200, 300).scrollY().scrollFade(ramp) }
            group = group.child(el().key("header").size(40, 24).shrink(0).bg(blue).stickyTop(0))
            for i in 0..<25 {
                group = group.child(row().key("row-\(i)").size(200, 32).shrink(0)
                    .child(el().size(100, 32).bg(red)).child(el().size(100, 32).bg(green)))
            }
            if nested {
                group = col().key("vp").size(200, 300).scrollY().scrollFade(ramp).child(group)
            }
            return el().size(200, 300).bg(Color(r: 0.1, g: 0.2, b: 0.35, a: 1)).child(group)
        }
        runtime.setSystemReducedTransparency(false)
        return runtime
    }

    private func move(_ rt: Runtime<Void>, to offset: Float, time: Double = 0.1) -> RenderFrame {
        rt.update { _, tx in tx.scrollToInstant("vp", x: 0, y: offset) }
        return rt.renderFrame(at: time)
    }

    @Test func sharpInteriorAndStripBounds() throws {
        let rt = list(blur: true, nested: true)
        _ = rt.renderFrame(at: 0)
        let frame = move(rt, to: 120)
        let original = try #require(frame.layerScrollFadeBlurs.first)
        #expect(original.exemptRanges.count == 1)
        let strip = try #require(original.stripLayout.strips[1])
        let expanded = frame.encodingScrollFadeStrips()
        let record = try #require(expanded.layerScrollFadeBlurs.first)
        #expect(record.exemptRanges.isEmpty)
        let marker = expanded.instances[Int(record.layerInstance)]
        #expect(marker.scrollStripEdge == 1)
        #expect(marker.rect == SIMD4(0, 0, 200, 50))
        #expect(strip.tmpRect == SIMD4(0, 0, 200, 48))
        #expect(!expanded.instances[..<Int(record.layerInstance)].contains { $0.params.y == KIND_LAYER })
        let headerInk = blue.simd4(srgb: frame.srgbBlend)
        let sticky = expanded.instances.filter { $0.fill == headerInk }
        #expect(sticky.count == 1)
        #expect(expanded.instances.last?.fill == headerInk)
        #expect(frame.layerScrollFadeBlurs == [original])
        let encoded = expanded.filters.packedWords(instances: expanded.instances)
        #expect(encoded[2 + 28] == Float(2).bitPattern)
        #expect(expanded.encodingScrollFadeStrips().instances == expanded.instances)
        let packet = try #require(try WebScenePacket(scene: frame, glyphUpdate: .none, imageUpdate: .none,
                                                     sequence: [7, 8]))
        #expect(packet.scene.instances == expanded.instances)
        let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: packet.byteCount, alignment: 8)
        defer { bytes.deallocate() }
        packet.write(to: bytes.baseAddress!)
        let start = WebScenePacket.headerSize + expanded.instances.count * 128 + 8 + (frame.fadeStops == .zero ? 0 : 8)
        #expect(bytes.load(fromByteOffset: start, as: UInt32.self) == 1)
        for i in encoded.indices {
            #expect(bytes.load(fromByteOffset: start + 4 + 4 * i, as: UInt32.self) == encoded[i])
        }
    }

    @Test func stickyRangeHashCoversAbsoluteSlotsAndRebasesAfterPaint() throws {
        let clip = SIMD4<Float>(0, 0, 200, 100)
        var draw = try #require(LayerScrollFadeBlurDraw(layerInstance: 1, clipRect: clip, edges: [
            .init(), .init(stripWidthPx: 20, sigmaEdgePx: 4), .init(), .init()
        ]))
        draw.exemptRanges = [.init(start: 2, end: 3, edgeMask: 2)]
        // rune_motion::Fx over the clip, four edge pairs, count and range.
        #expect(draw.stateHash == 0x1159_5868_1991_1a1e)
        var marker = RenderInstance.beginLayer(bounds: clip, clip: clip)
        marker.params.w = layerScrollFadeBlurParam
        marker.uv = packU64ToFloat4(draw.stateHash)
        let paint = RenderInstance(rect: clip, fill: SIMD4(1, 0, 0, 1))
        var frame = RenderFrame(width: 200, height: 100,
            instances: Array(repeating: paint, count: 5) + [marker, paint, .endLayer()])
        frame.layerScrollFadeBlurs = [draw]
        frame.knownGlyphMaskUse = true
        frame.baseGlyphUsedRows = 91
        frame.filters.remap(to: frame.instances)
        frame.refreshStickyMarkerHashes()
        let rebased = try #require(frame.layerScrollFadeBlurs.first)
        #expect(rebased.layerInstance == 5)
        #expect(rebased.exemptRanges == [.init(start: 6, end: 7, edgeMask: 2)])
        #expect(rebased.stateHash == 0x2b6d_3044_a305_2b3d)
        #expect(frame.instances[5].uv == packU64ToFloat4(rebased.stateHash))
        #expect(frame.knownGlyphMaskUse == true && frame.baseGlyphUsedRows == 91)
    }

    @Test func rebasedCaptureKeepsNestedFilterAndSubrangeOrder() throws {
        let clip = SIMD4<Float>(0, 0, 200, 100)
        let original = try #require(LayerScrollFadeBlurDraw(layerInstance: 1, clipRect: clip, edges: [
            .init(), .init(stripWidthPx: 20, sigmaEdgePx: 4), .init(), .init()
        ]))
        var marker = RenderInstance.beginLayer(bounds: clip, clip: clip)
        marker.params.w = layerScrollFadeBlurParam
        marker.uv = packU64ToFloat4(original.stateHash)
        let paint = RenderInstance(rect: clip, fill: SIMD4(1, 0, 0, 1))
        let mask = LayerMaskDraw(layerInstance: 2, boxRect: clip, angle: 0, stops: [(0, 0), (1, 1)])
        var inner = RenderInstance.beginLayer(bounds: clip, clip: clip)
        inner.params.w = layerMaskParam
        inner.uv = packU64ToFloat4(mask.stateHash)
        var frame = RenderFrame(width: 200, height: 100,
            instances: [paint, marker, inner, paint, .endLayer(), .endLayer(), paint],
            marks: [10, 0, 0, 11, 0, 0, 12])
        frame.layerMasks = [mask]
        frame.layerScrollFadeBlurs = [original]
        var requested: Range<Int>? = 1..<6
        let encoded = frame.encodingScrollFadeStrips(range: &requested)
        let result = try #require(requested)
        #expect(result == (1..<(encoded.instances.count - 1)))
        #expect(encoded.marks.filter { $0 != 0 } == [10, 11, 11, 12])
        #expect(encoded.layerMasks.count == 2)
        for copy in encoded.layerMasks {
            #expect(result.contains(Int(copy.layerInstance)))
            #expect(encoded.instances[Int(copy.layerInstance)].uv == packU64ToFloat4(copy.stateHash))
        }
        var split: Range<Int>? = 3..<6
        let invalid = frame.encodingScrollFadeStrips(range: &split)
        #expect(invalid.instances == frame.instances)
        // A manually prepared frame must not move one primitive outside
        // of its enclosing alpha mask by declaring it sticky.
        var splitMask = original
        splitMask.exemptRanges = [.init(start: 3, end: 4, edgeMask: 2)]
        frame.layerScrollFadeBlurs = [splitMask]
        frame.instances[1].uv = packU64ToFloat4(splitMask.stateHash)
        #expect(frame.encodingScrollFadeStrips().instances == frame.instances)
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @Test(arguments: [false, true]) func sharpStickyAndStripReuse(nested: Bool) throws {
        let rt = list(blur: true, nested: nested)
        let plain = list(blur: false, nested: nested)
        let gpu = try OffscreenGPURenderer()
        let initial = rt.renderFrame(at: 0)
        _ = plain.renderFrame(at: 0)
        _ = try gpu.renderOffscreen(initial)
        let zero = gpu.layerStats()
        #expect(zero.targets == 0 && zero.bytes == 0 && zero.extraPasses == 0)
        let painted = move(rt, to: 120)
        let image = try gpu.renderOffscreen(painted)
        let active = gpu.layerStats()
        #expect(active.targets == 1 && active.extraPasses == 2)
        #expect(active.bytes > 0 && active.bytes < 2 * 256 * 320 * 4)
        let second = try gpu.renderOffscreen(painted)
        #expect(second.rgba == image.rgba)
        #expect(gpu.layerStats().extraPasses == 0)
        try gpu.giveBack()
        #expect(gpu.layerStats().targets == 1)
        try gpu.giveBack(all: true)
        #expect(gpu.layerStats().targets == 0 && gpu.layerStats().bytes == 0)
        let restored = try gpu.renderOffscreen(painted)
        #expect(restored.rgba == image.rgba)
        #expect(gpu.layerStats().extraPasses == 2)
        let reset = move(rt, to: 0, time: 0.2)
        _ = try gpu.renderOffscreen(reset)
        #expect(gpu.layerStats().targets == 0 && gpu.layerStats().bytes == 0)
        let ordinary = try gpu.renderOffscreen(move(plain, to: 120))
        #expect(image.pixel(x: 150, y: 4) == ordinary.pixel(x: 150, y: 4))
        let badge = image.pixel(x: 20, y: 12)
        #expect(badge == ordinary.pixel(x: 20, y: 12))
        #expect(badge.z > 230 && badge.x < 20)
        #expect(image.pixel(x: 99, y: 26).y > ordinary.pixel(x: 99, y: 26).y)
        #expect(image.pixel(x: 100, y: 26).x > ordinary.pixel(x: 100, y: 26).x)
        #expect(image.pixel(x: 98, y: 120) == ordinary.pixel(x: 98, y: 120))
        #expect(image.pixel(x: 101, y: 120) == ordinary.pixel(x: 101, y: 120))
    }

    @Test func fourEdgesPartitionAnOffsetViewportOnceAndRefreshChangedPixels() throws {
        let gpu = try OffscreenGPURenderer()
        let clip = SIMD4<Float>(16, 24, 48, 48)
        let draw = try #require(LayerScrollFadeBlurDraw(layerInstance: 0, clipRect: clip, edges:
            Array(repeating: .init(stripWidthPx: 6, sigmaEdgePx: 2), count: 4)))
        var marker = RenderInstance.beginLayer(bounds: SIMD4(16, 24, 32, 24), clip: clip)
        marker.params.w = layerScrollFadeBlurParam
        marker.uv = packU64ToFloat4(draw.stateHash)
        // A uniform translucent field makes a double draw at a corner or
        // a hole at a strip boundary visible in the resulting alpha.
        var frame = RenderFrame(width: 72, height: 72, clearColor: .zero, instances: [
            marker, RenderInstance(rect: SIMD4(0, 0, 72, 72), fill: SIMD4(0.5, 0, 0, 0.5)), .endLayer()
        ])
        frame.layerScrollFadeBlurs = [draw]
        let result = try gpu.renderOffscreen(frame)
        #expect(gpu.layerStats().targets == 4 && gpu.layerStats().extraPasses == 8)
        var difference = 0
        for y in 0..<72 {
            for x in 0..<72 {
                let expected = (16..<48).contains(x) && (24..<48).contains(y) ? 128 : 0
                difference = max(difference, abs(Int(result.pixel(x: x, y: y).w) - expected))
            }
        }
        #expect(difference <= 1)
        let cached = try gpu.renderOffscreen(frame)
        #expect(cached == result && gpu.layerStats().extraPasses == 0)
        frame.instances[1].fill = SIMD4(0, 0.25, 0, 0.25)
        let changed = try gpu.renderOffscreen(frame)
        #expect(gpu.layerStats().extraPasses == 8)
        let corner = changed.pixel(x: 16, y: 24)
        #expect(corner.y > 0 && corner.x == 0 && abs(Int(corner.w) - 64) <= 1)
    }

    @Test func horizontalProgressiveBlur() throws {
        let gpu = try OffscreenGPURenderer()
        func paint(_ blur: Bool) throws -> Frame {
            let (red, green) = (self.red, self.green)
            let rt = Runtime(state: (), viewport: Vec2(300, 120), pixelScale: 1) { _, _ in
                let fade = ScrollFade.strength(48).withEnd(.strength(16))
                var vp: El<Void> = row().key("vp").size(300, 120).scrollX()
                    .scrollFade(blur ? fade.blur(7.7) : fade)
                for i in 0..<20 {
                    vp = vp.child(col().key("column-\(i)").size(40, 120).shrink(0)
                        .child(el().size(40, 60).bg(red)).child(el().size(40, 60).bg(green)))
                }
                return el().size(300, 120).bg(.black).child(vp)
            }
            rt.setSystemReducedTransparency(false)
            _ = rt.renderFrame(at: 0)
            rt.update { _, tx in tx.scrollToInstant("vp", x: 120, y: 0) }
            return try gpu.renderOffscreen(rt.renderFrame(at: 0.1))
        }
        let normal = try paint(false)
        let blurred = try paint(true)
        #expect(gpu.layerStats().targets == 1 && gpu.layerStats().extraPasses == 2)
        #expect(blurred.pixel(x: 26, y: 59).y > normal.pixel(x: 26, y: 59).y)
        #expect(blurred.pixel(x: 26, y: 60).x > normal.pixel(x: 26, y: 60).x)
        #expect(blurred.pixel(x: 120, y: 59) == normal.pixel(x: 120, y: 59))
        #expect(blurred.pixel(x: 120, y: 60) == normal.pixel(x: 120, y: 60))
    }
    #endif
}

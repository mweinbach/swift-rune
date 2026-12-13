import Rune
import RuneDemoRendering
import RuneFX
import RuneLight
import Testing

@Suite("WASI demo pass encoding")
struct BrowserDemoPassTests {
    private let viewport: SIMD2<UInt32> = [257, 125]

    private func records(_ passes: DemoWebPasses) throws -> [(op: UInt32, data: [UInt32])] {
        let words = passes.words
        #expect(words[0] == UInt32(words.count))
        #expect(words[1] == 0x314d4452)
        #expect(words[3] == viewport.x && words[4] == viewport.y)
        var records: [(UInt32, [UInt32])] = []
        var i = 5
        while i < words.count {
            try #require(i + 2 <= words.count)
            let end = i + 2 + Int(words[i + 1])
            try #require(end <= words.count)
            records.append((words[i], Array(words[(i + 2)..<end])))
            i = end
        }
        return records
    }

    @Test func slicedPaintPreservesFadeWordsAndInterleavesCulledLayers() throws {
        let passes = DemoWebPasses(viewport: viewport, simulation: nil)
        let fade: SIMD4<UInt32> = [0xff800011, 0x7fffffff, 8, 0xfabcdef0]
        let painted = RenderInstance(rect: [8, 2, 5, 6], fade: fade)
        let ui = ScaledPaint(frame: RenderFrame(width: 257, height: 125, srgbBlend: false,
                                                instances: [RenderInstance(), painted]), scale: 1)
        let pulse = Fx.glow(GlowParams(color: RuneFX.rgb(0xff5500)))
        let layers = [pulse.on(.rounded(x: -2048, y: 16, w: 8, h: 8, radius: 2)),
                      pulse.on(.rounded(x: 40, y: 32, w: 24, h: 24, radius: 2))]
        try passes.effects(layers, scale: 1, clip: NO_CLIP, hasSource: false, mask: false,
                           blurBackdrop: true) { i in
            try passes.paint(ui, range: i..<(i + 1), to: .scene, load: i == 0 ? .clear(.zero) : .load)
        }
        passes.combine(.resolve, .scene, .scene, to: .output, clip: NO_CLIP, opacity: 1)
        let draws = try records(passes)
        try #require(draws.map(\.op) == [5, 1, 1, 6, 2])
        #expect(draws[0].data[0] == 1)
        #expect(draws[1].data[1] == 1 && draws[2].data[1] == 0)
        #expect(draws[2].data.count == 6 + 32)
        #expect(Array(draws[2].data.suffix(4)) == [fade.x, fade.y, fade.z, fade.w])
        #expect(draws[3].data[0] == 1 && draws[3].data[1] == 0)
        #expect(draws[4].data[3] == UInt32(DemoPlane.output.rawValue))
    }

    @Test func lightingPacksOddSizesAndLimitsTheLightArray() throws {
        let passes = DemoWebPasses(viewport: viewport, simulation: nil)
        let scene = LightScene(prims: [Prim.rect(16, 16, 24, 24).raised(8)],
                               lights: Array(repeating: Light.point(48, 32, 32), count: 11))
        passes.light(scene, base: .base, text: .text, to: .run)
        let draw = try #require(try records(passes).first)
        #expect(draw.op == 3)
        let packed = draw.data
        try #require(packed.count == 39 + 24 + 8 * 16)
        #expect(packed[3...8].map(Float.init(bitPattern:)) == [257, 125, 129, 63, 48, 16])
        #expect(packed[15] == 1 && packed[16] == 8)
        #expect(packed[17] == lightCascades && packed[18] & 4 == 0)
    }

    @Test func inlineEffectsUseTheOriginalInstanceIndexAndKeepFireHistory() throws {
        let sim = FireSim()
        let shape = FxShape.rounded(x: 16, y: 60, w: 60, h: 24, radius: 4)
        var previous: UInt32?
        for time: Float in [0.1, 0.15] {
            let passes = DemoWebPasses(viewport: viewport, simulation: sim, inline: true)
            let layer = Fx.fire(FireParams()).on(shape).at(time)
            passes.inlineEffects([layer], slots: [FxSlot(scale: 1)], indices: [391: 0],
                                 options: FxOptions(dither: true, srgbBlend: true))
            #expect(passes.words[2] == 1)
            let commands = try records(passes)
            let effect = try #require(commands.last)
            #expect(effect.op == 6)
            #expect(effect.data[0] == 391 && effect.data[1] == 0)
            #expect(effect.data[3] & 16 != 0)
            let grid = effect.data[4]
            if let previous { #expect(grid == previous) }
            previous = grid
            let batch = try #require(commands.first { $0.op == 4 && $0.data[0] == grid })
            #expect(batch.data.count > 27)
            #expect(batch.data[2] == UInt32(FireSim.jacobiIterations))
            let prepare = try #require(commands.first { $0.op == 5 })
            #expect(prepare.data[1] == 12)
        }
    }
}

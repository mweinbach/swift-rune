import Testing
@testable import Rune

@Suite("Banded shadows and border rings")
struct ClippedShadowBandTests {
    private typealias V = SIMD4<Float>

    private func crisp(_ rect: V, radius: Float = 0) -> RenderInstance {
        RenderInstance(rect: rect, radii: V(repeating: radius), fill: V(repeating: 0.06),
                       border: .zero, params: [0, KIND_RECT, 0, 1], uv: .zero,
                       clip: NO_CLIP, fade: .zero)
    }

    private func shadow(_ instance: RenderInstance, caster: V) -> [RenderInstance] {
        var commands = [RenderInstance]()
        var marks = [UInt32]()
        PaintBands.pushShadow(into: &commands, marks: &marks, inst: instance,
                              caster: caster, radii: instance.radii)
        #expect(marks.count == commands.count && marks.allSatisfy { $0 == 0 })
        return commands
    }

    private func check(_ commands: [RenderInstance], count: Int, whole: V, hole: V) {
        func area(_ edges: V) -> Float {
            max(0, edges.z - edges.x) * max(0, edges.w - edges.y)
        }
        #expect(commands.count == count)
        var areaSum: Float = 0
        var windows = [V]()
        for command in commands {
            let r = command.rect, uv = command.uv
            #expect(uv.z <= -1)
            let bounds = V(r.x + uv.x, r.y + uv.y, r.x - uv.z, r.y + uv.w)
            for prev in windows {
                let overlap = V(max(bounds.x, prev.x), max(bounds.y, prev.y),
                                min(bounds.z, prev.z), min(bounds.w, prev.w))
                #expect(area(overlap) == 0)
            }
            windows.append(bounds)
            areaSum += area(bounds)
        }
        #expect(areaSum == area(whole) - area(hole))
        #expect(areaSum < area(whole) * 0.10)
    }

    @Test func translucentRingPartitionsOnlyTheEdges() {
        var ring = crisp([40, 20, 1001, 801], radius: 10.5)
        ring.fill = .zero
        ring.border = V(repeating: 0.16)
        ring.params.x = 0.5
        var commands = [RenderInstance]()
        var marks = [UInt32]()
        PaintBands.pushRing(into: &commands, marks: &marks, inst: ring)
        check(commands, count: 4, whole: [39, 19, 1042, 822], hole: [52.5, 32.5, 1028.5, 808.5])
        for var command in commands {
            command.uv = .zero
            #expect(command == ring)
        }
    }

    @Test func crispOffsetOmitsHiddenSidesAndKeepsTheBandMarker() {
        check(shadow(crisp([260, 39.5, 1000, 800], radius: 10), caster: [260, 40, 1000, 800]),
              count: 4, whole: [259, 38.5, 1261, 840.5], hole: [271, 51, 1249, 829])
        let caster: V = [100, 100, 600, 400]
        check(shadow(crisp([100, 98, 600, 400]), caster: caster),
              count: 3, whole: [99, 97, 701, 499], hole: [101, 101, 699, 499])
        check(shadow(crisp([104, 104, 600, 400]), caster: caster),
              count: 2, whole: [103, 103, 705, 505], hole: [103, 103, 699, 499])
        check(shadow(crisp([100.5, 100, 600, 400]), caster: caster),
              count: 4, whole: [99.5, 99, 701.5, 501], hole: [101.5, 101, 699, 499])
        #expect(shadow(crisp([120, 120, 300, 200]), caster: caster).isEmpty)
        let invalid = shadow(crisp([.nan, 0, 600, 400]), caster: caster)
        #expect(invalid.count == 1 && invalid.first?.uv == .zero)
    }

    private func pixels(_ scene: CpuBootScene) throws -> [UInt8] {
        var target = CpuBootTarget(width: 240, height: 200)
        _ = try CpuPainter(threads: 1).paint(scene, into: &target)
        return target.toRGBA8Tight()
    }

    @Test func fractionalClipKeepsVisibleShadowBleed() throws {
        let rect: V = [20, 20, 200, 160]
        var caster = crisp(rect), glow = crisp([20, 19.5, 200, 160])
        caster.fill = [0, 0, 0, 1]
        glow.fill = V(repeating: 0.5)
        glow.clip = [60.5, 20, 220, 180]
        caster.clip = glow.clip
        let commands = shadow(glow, caster: rect)
        try #require(commands.count == 4)
        #expect(glow.rect.x - commands[1].uv.z >= 61)
        func render(_ draws: [RenderInstance]) throws -> [UInt8] {
            try pixels(CpuBootScene(instances: draws, size: (240, 200), clear: [0, 0, 0, 1]))
        }
        let banded = try render(commands + [caster])
        let full = try render([glow, caster])
        #expect(banded.elementsEqual(full))
        #expect(banded[(100 * 240 + 60) * 4] > 0)
        var faded = glow, rounded = glow, invalid = glow
        faded.fade.x = Float(16).bitPattern
        rounded.fade.w = Float(10).bitPattern
        invalid.clip.x = .nan
        for item in [faded, rounded, invalid] {
            let result = shadow(item, caster: rect)
            #expect(result.count == 1 && result.first?.uv == .zero)
        }
    }

    @Test func selfClippedRoundedSheetKeepsExteriorShadowBands() throws {
        for continuous in [false, true] {
            let runtime = Runtime(state: (), viewport: Vec2(480, 380), pixelScale: 1) { _, _ in
                el().size(480, 380).child(
                    el().absolute(x: 40, y: 40).size(400, 300).rounded(16)
                        .continuousCorners(continuous).clipRounded(16).bg(.black)
                        .boxShadow(Shadow(x: 2, y: 5, blur: 18, color: Color.white.alpha(0.5)))
                )
            }
            let draws = runtime.renderFrame(at: 0).instances
            let bands = draws.filter { $0.params.y == KIND_SHADOW }
            try #require(bands.count == 4)
            #expect(bands.allSatisfy { $0.uv.z < 0 })
            var whole = bands[0]
            whole.uv = .zero
            let merged = [whole] + draws.filter { $0.params.y != KIND_SHADOW }
            func render(_ draws: [RenderInstance]) throws -> [UInt8] {
                try pixels(CpuBootScene(instances: draws, size: (480, 380), clear: [0, 0, 0, 1]))
            }
            let actual = try render(draws)
            let expected = try render(merged)
            #expect(actual.elementsEqual(expected))
        }
    }

    @Test func tighterMaskKeepsTheWholeShadow() {
        let runtime = Runtime(state: (), viewport: Vec2(480, 380), pixelScale: 1) { _, _ in
            el().size(480, 380).child(
                el().absolute(x: 40, y: 40).size(400, 300).rounded(4)
                    .clipRounded(tl: 24, tr: 24, br: 24, bl: 24).bg(.black)
                    .boxShadow(Shadow(x: 2, y: 5, blur: 18, color: Color.white.alpha(0.5)))
            )
        }
        let shadows = runtime.renderFrame(at: 0).instances.filter { $0.params.y == KIND_SHADOW }
        #expect(shadows.count == 1)
        #expect(shadows.first?.uv == .zero)
    }

    @Test func ownRoundedClipDoesNotPunchAHoleThroughTheCaster() throws {
        let runtime = Runtime(state: (), viewport: Vec2(240, 200), pixelScale: 1) { _, _ in
            el().size(240, 200).bg(.black).child(
                el().absolute(x: 0, y: 0).size(200, 160).bg(.black).clipRounded(40)
                    .boxShadow(Shadow(x: 0, y: -0.5, blur: 0, color: Color.white.alpha(0.5)))
            )
        }
        let frame = runtime.renderFrame(at: 0)
        #expect(!frame.instances.contains { $0.params.y == KIND_RECT && $0.uv.z < 0 })
        let rgba = try pixels(CpuBootScene(frame: frame))
        let index = (11 * 240 + 11) * 4
        #expect(rgba[index...index + 2].allSatisfy { $0 >= 12 })
    }
}

import Testing
import RuneMotion
@testable import Rune

@Suite("Screen-unit zoom and local overrides")
struct ScreenUnitPaintTests {
    private func line(_ width: Float) -> Shape {
        Shape().line([0, 10], [100, 10], width: width, cap: .butt, color: .white)
    }

    @Test func overridesAreIndependentAndInherited() {
        #expect(MemoryLayout<ScreenUnitOverride>.size == 1)
        var flags = ScreenUnitOverride()
        #expect(flags.resolve(.none) == .none)
        #expect(flags.resolve(.all) == .all)
        flags.strokes = true
        #expect(flags.resolve(.none) == .strokes)
        #expect(flags.resolve(.text) == .all)
        flags.strokes = false
        #expect(flags.resolve(.all) == .text)
        flags.text = false
        #expect(flags.resolve(.all) == .none)
        let untouched: El<Int> = el()
        #expect(untouched._cold == nil)
        #expect(untouched.resolveScreenScale(.all) == .all)
        #expect(untouched.scaleMode(.layer).resolveScreenScale(.all) == .none)
        #expect(untouched.nonScalingStrokes().screenText().resolveScreenScale(.none) == .all)
        #expect(!ScreenScale.none.any && ScreenScale.strokes.any && ScreenScale.text.any && ScreenScale.all.any)
    }

    @Test(arguments: [Float(1), 2])
    func onlyDimensionsOfStrokesAndOutlinesIgnoreZoom(scale: Float) throws {
        let blue = Color(r: 0, g: 0, b: 1, a: 1)
        let red = Color(r: 1, g: 0, b: 0, a: 1)
        let shape = line(1.5).roundedRect([0, 20, 80, 40], radius: 12, color: blue)
        let rt = Runtime<Live<Float>>(state: Live(0.25), viewport: Vec2(400, 300), pixelScale: scale) { zoom, _ in
            let box: El<Live<Float>> = el().size(100, 80)
            let solid = box.absolute(x: 10, y: 10).rounded(16).bg(Color(r: 0.1, g: 0.2, b: 0.3, a: 1))
                .border(2, .white).outline(width: 2, offset: 3, color: red)
            let dashed = box.absolute(x: 130, y: 10).dashedBorder(1, .white, dash: 6, gap: 4, phase: 2)
            let sides = box.absolute(x: 10, y: 110).borderSides(top: 1, right: 2, bottom: 3, left: 4, color: .white)
            return el().size(400, 300).origin(0, 0).liveScaleScreen(zoom, .strokes)
                .child(solid).child(dashed).child(sides).child(box.absolute(x: 130, y: 110).shape(shape))
        }
        let items = rt.renderFrame(at: 0).instances
        let line = try #require(items.first { $0.params.y == KIND_SEGMENT })
        #expect(abs(line.params.x * 2 - 1.5 * scale) < 0.0001)
        let rects = items.filter { $0.params.y == KIND_RECT }
        let shapeBox = try #require(rects.first { $0.fill.z > 0.9 })
        #expect(abs(shapeBox.radii.x - 3 * scale) < 0.001)
        #expect(abs(shapeBox.rect.z - 20 * scale) < 0.1)
        let solid = try #require(rects.first { $0.fill.x > 0.01 && $0.border.y > 0.9 })
        #expect(abs(solid.params.x - 2 * scale) < 0.0001)
        #expect(abs(solid.radii.x - 4 * scale) < 0.001)
        let outline = try #require(rects.first { $0.fill.w == 0 && $0.border.x > 0.9 && $0.border.y < 0.1 })
        #expect(abs(outline.params.x - 2 * scale) < 0.0001)
        #expect(abs(outline.rect.z - solid.rect.z - 10 * scale) < 0.1)
        let dashed = try #require(items.first { $0.params.y == KIND_DASHED })
        #expect(abs(dashed.params.x - scale) < 0.0001)
        #expect(dashed.uv.x == 6 * scale && dashed.uv.y == 4 * scale && dashed.uv.z == 2 * scale)
        let sides = try #require(rects.first { $0.uv.w > 0.5 })
        #expect(sides.uv == SIMD4<Float>(1, 2, 3, 4) * scale)
    }

    @Test func textAnchorsAndClicksFollowTheUnscaledChip() throws {
        let zoom = Live<Float>(0.25)
        let rt = Runtime<Int>(state: 0, viewport: Vec2(400, 300), pixelScale: 1) { _, _ in
            let parent: El<Int> = el().key("parent").size(200, 100).bg(.white).absolute(x: 80, y: 40)
            let chip: El<Int> = text("Chip").key("chip").size(100, 32).origin(0, 0)
                .bg(.black).border(2, .white).absolute(x: 200, y: 80).onClick { n, _ in n += 1 }
            let center: El<Int> = text("Centred").key("center").size(100, 32).absolute(x: 200, y: 200)
            return el().size(400, 300).origin(0, 0).liveScaleScreen(zoom, .text)
                .child(parent).child(chip).child(center)
        }
        _ = rt.renderFrame(at: 0)
        let parent = try #require(rt.element(byKey: "parent"))
        let chip = try #require(rt.element(byKey: "chip"))
        let center = try #require(rt.element(byKey: "center"))
        #expect(parent.rect[0] == 20 && parent.rect[1] == 10 && parent.rect[2] == 50 && parent.rect[3] == 25)
        #expect(chip.rect[0] == 50 && chip.rect[1] == 20 && chip.rect[2] == 100 && chip.rect[3] == 32)
        #expect(center.rect[0] == 12.5 && center.rect[1] == 38 && center.rect[2] == 100 && center.rect[3] == 32)
        #expect(rt.contains("chip", x: 130, y: 36))
        #expect(!rt.contains("chip", x: 160, y: 36))
        for x: Float in [130, 160] {
            let point = Vec2(x, 36)
            let t = Double(x) / 1000
            rt.pointerMove(to: point, at: t)
            rt.pointerDown(at: point, at: t)
            rt.pointerUp(at: point, at: t)
            _ = rt.renderFrame(at: t)
            #expect(rt.state == 1)
        }
    }

    @Test func nestedScaleAndLocalOverrides() throws {
        let shape = line(2)
        let rt = Runtime<Int>(state: 0, viewport: Vec2(400, 300), pixelScale: 1) { _, _ in
            let line: El<Int> = el().size(100, 24).shape(shape)
            let label: El<Int> = text("A").size(36, 24).origin(0, 0)
            let group: El<Int> = el().size(400, 300).origin(0, 0).scale(0.5)
                .child(line.absolute(x: 0, y: 0))
                .child(line.absolute(x: 0, y: 60).nonScalingStrokes(false))
                .child(line.absolute(x: 0, y: 120).scaleMode(.layer))
                .child(line.absolute(x: 0, y: 180).scaleMode(.layer).nonScalingStrokes())
                .child(label.key("a").absolute(x: 200, y: 100))
                .child(label.key("b").absolute(x: 200, y: 160).screenText(false))
                .child(label.key("c").absolute(x: 200, y: 220).scaleMode(.layer))
                .child(label.key("d").absolute(x: 200, y: 280).scaleMode(.layer).screenText())
            return el().size(400, 300).origin(0, 0).scale(0.5).scaleMode(.screenUnits).child(group)
        }
        let segments = rt.renderFrame(at: 0).instances.filter { $0.params.y == KIND_SEGMENT }
        #expect(segments.map { $0.params.x * 2 } == [2, 0.5, 0.5, 2])
        let first = try #require(segments.first)
        #expect(abs(first.radii.z - first.radii.x - 25) < 0.1)
        let a = try #require(rt.element(byKey: "a"))
        #expect(a.rect[0] == 50 && a.rect[1] == 25 && a.rect[2] == 36)
        #expect(rt.element(byKey: "b")?.rect[2] == 9)
        #expect(rt.element(byKey: "c")?.rect[2] == 9)
        #expect(rt.element(byKey: "d")?.rect[2] == 36)
    }
}

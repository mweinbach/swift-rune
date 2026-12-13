import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Mounted-scene repainting at a caller-selected device scale")
struct IsolatedScaledPaintTests {
    private final class Probe {
        var views = 0
        var layouts = 0
    }

    private func scene(scale: Float = 1, probe: Probe? = nil) -> Runtime<Void> {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(200, 100), pixelScale: scale) { _, _ in
            probe?.views += 1
            return el().sizeFull().bg(Color(r: 0.1, g: 0.1, b: 0.12))
                .onLayoutAny { _, _ in probe?.layouts += 1 }
                .child(el().key("card").absolute(x: 20, y: 12).size(160, 64).rounded(8)
                    .bg(Color(r: 0.2, g: 0.4, b: 0.9)).mark(42)
                    .child(text("Hello Rune").font(TextStyle(size: 16)).color(.white)))
        }
        runtime.fontSmoothing = .off
        return runtime
    }

    private func glyphs(_ frame: RenderFrame) -> [RenderInstance] {
        frame.instances.filter { $0.params.y == KIND_GLYPH && $0.rect.z > 0 && $0.rect.w > 0 }
    }

    // Mask borders occupy a fixed number of texels at each resolution.
    // Measure actual ink so that scaling does not multiply those borders.
    private func inkWidth(_ frame: RenderFrame) throws -> Float {
        let pages = frame.glyphPages
        var width: Float = 0
        for glyph in glyphs(frame) {
            if glyph.radii.w > 0 {
                width += glyph.rect.z
                continue
            }
            let index = Int(glyph.params.z)
            try #require(pages.indices.contains(index) || (index == 0 && pages.isEmpty))
            let page = pages.isEmpty ? frame.glyphs : pages[index]
            let texels = page.texels
            let x = Int(glyph.uv.x), y = Int(glyph.uv.y)
            let w = Int(glyph.rect.z.rounded()), h = Int(glyph.rect.w.rounded())
            try #require(x >= 0 && y >= 0 && x + w <= page.width && y + h <= page.height)
            try #require(texels.count >= page.width * page.height)
            var left = w, right = 0
            for row in y..<(y + h) {
                let start = row * page.width + x
                for column in 0..<w where texels[start + column] > 0 {
                    left = min(left, column)
                    right = max(right, column + 1)
                }
            }
            try #require(right > left)
            width += Float(right - left)
        }
        return width
    }

    private func assertCrisp(_ glyphs: [RenderInstance]) {
        #expect(!glyphs.isEmpty)
        for instance in glyphs where instance.radii.w <= 0 {
            #expect(instance.radii.x == 0)
            #expect(instance.uv.z == 0)
            #expect(instance.uv.w == 0)
        }
    }

    @Test func rejectsInvalidSizesAndNeverInvokesTheView() throws {
        let probe = Probe()
        let runtime = scene(probe: probe)
        #expect(throws: SubtreeCaptureError.self) { try runtime.paintAtScale(2).get() }
        #expect(throws: SubtreeCaptureError.self) { try runtime.paintSubtreeAtScale("card", scale: 2).get() }
        #expect(probe.views == 0)
        _ = runtime.renderFrame(at: 0)
        let calls = probe.views
        for factor: Float in [0, -0.0, -1, -3.5, .nan, .infinity, -.infinity] {
            #expect(throws: SubtreeCaptureError.self) { try runtime.paintAtScale(factor).get() }
            #expect(throws: SubtreeCaptureError.self) { try runtime.paintSubtreeAtScale("card", scale: factor).get() }
        }
        for factor: Float in [1e-5, 1000] {
            #expect(throws: SubtreeCaptureError.self) { try runtime.paintAtScale(factor).get() }
        }
        #expect(throws: SubtreeCaptureError.self) { try runtime.paintSubtreeAtScale("missing", scale: 2).get() }
        #expect(runtime.pixelScale == 1)
        #expect(probe.views == calls)
    }

    @Test func rerasterizesGlyphsAtTargetResolutionWithoutASecondCommit() throws {
        let probe = Probe()
        let runtime = scene(probe: probe)
        let first = runtime.renderFrame(at: 0)
        let initial = glyphs(first)
        let maxHeight = initial.map(\.rect.w).max() ?? 0
        let baseWidth = initial.reduce(Float(0)) { $0 + $1.rect.z }
        let baseInk = try inkWidth(first)
        let calls = probe.views
        let layoutCalls = probe.layouts
        #expect(layoutCalls > 0)
        let paintCount = runtime.paintCount
        let firstFrameGeometry = runtime.lastElements
        #expect(maxHeight >= 6)

        for factor: Float in [2, 3, 6] {
            let paint = try runtime.paintAtScale(factor).get()
            #expect(paint.size.width == UInt32(200 * factor))
            #expect(paint.size.height == UInt32(100 * factor))
            #expect(paint.scale == factor && paint.grayscaleText)
            let rect = try #require(paint.instances.first { $0.params.y == KIND_RECT && $0.rect.z == 160 * factor })
            #expect(rect.rect == SIMD4<Float>(20, 12, 160, 64) * factor)
            #expect(abs(rect.radii.x - 8 * factor) < 0.5)
            let native = glyphs(scene(scale: factor).renderFrame(at: 0))
            let scaled = glyphs(paint.frame)
            assertCrisp(scaled)
            #expect(scaled.count == initial.count)
            let height = scaled.map(\.rect.w).max() ?? 0
            let nativeHeight = native.map(\.rect.w).max() ?? 0
            let width = scaled.reduce(Float(0)) { $0 + $1.rect.z }
            #expect(height > maxHeight && abs(height - nativeHeight) <= 2)
            if factor <= 3 { #expect(width > baseWidth * factor * 0.7) }
            let ink = try inkWidth(paint.frame)
            #expect(ink > baseInk * factor * 0.7)
            #expect(scaled.count == native.count)
            for (a, b) in zip(scaled, native) { #expect(abs(a.rect.z - b.rect.z) <= 2) }
            if factor == 6 { #expect(height >= maxHeight * 4.5) }
        }
        #expect(probe.views == calls)
        #expect(probe.layouts == layoutCalls)
        #expect(runtime.paintCount == paintCount)
        #expect(runtime.pixelScale == 1)
        #expect(runtime.lastElements.map(\.rect) == firstFrameGeometry.map(\.rect))
        #expect(glyphs(runtime.renderFrame(at: 0.016)).map(\.rect) == initial.map(\.rect))
    }

    @Test func paintsFromRetinaToThreeTimesAndKeepsSubpixelConfiguration() throws {
        let runtime = scene(scale: 2)
        runtime.fontSmoothing = .clearType
        let first = runtime.renderFrame(at: 0)
        let original = runtime.textSystem.smoothing
        let paint = try runtime.paintAtScale(3).get()
        #expect(paint.size.width == 600 && paint.size.height == 300)
        let native = glyphs(scene(scale: 3).renderFrame(at: 0))
        let scaled = glyphs(paint.frame)
        let expectedHeight = native.map(\.rect.w).max() ?? 0
        #expect(expectedHeight >= 20)
        #expect(scaled.count == native.count)
        assertCrisp(scaled)
        #expect(abs((scaled.map(\.rect.w).max() ?? 0) - expectedHeight) <= 2)
        #expect(runtime.pixelScale == 2)
        #expect(runtime.fontSmoothing == .clearType)
        #expect(runtime.textSystem.smoothing == original)
        #expect(runtime.renderFrame(at: 0.016).instances == first.instances)
    }

    @Test func sameScaleAndFractionalTargetUseThePresentedWindowGeometry() throws {
        let runtime = scene()
        let live = runtime.renderFrame(at: 0)
        let same = try runtime.paintAtScale(1).get()
        #expect(live.instances == same.instances)
        #expect(live.marks == same.marks)
        let quarter = try runtime.paintAtScale(0.25).get()
        #expect(quarter.size.width == 50 && quarter.size.height == 25)
        #expect(quarter.instances.contains { $0.rect == SIMD4<Float>(5, 3, 40, 16) })
    }

    @Test func subtreeReusesInheritedZoomAndScreenUnits() throws {
        func zoomed(_ scale: Float) -> Runtime<Void> {
            let runtime = Runtime<Void>(state: (), viewport: Vec2(300, 200), pixelScale: scale) { _, _ in
                let line = Shape().line(Vec2(0, 4), Vec2(80, 4), width: 2, cap: .butt, color: .white)
                let tag: El<Void> = text("Tag").key("tag").font(TextStyle(size: 14)).color(.white)
                    .origin(0, 0).absolute(x: 10, y: 25).mark(3)
                let tiny: El<Void> = text("Tag").font(TextStyle(size: 14)).color(.white).screenText(false)
                    .origin(0, 0).absolute(x: 10, y: 55).mark(4)
                let card: El<Void> = el().key("card").absolute(x: 40, y: 20).size(120, 80)
                    .bg(Color(r: 0.1, g: 0.2, b: 0.3)).border(2, .white).mark(1)
                    .child(el().absolute(x: 10, y: 10).size(80, 10).shape(line).mark(2))
                    .child(tag).child(tiny)
                return el().size(300, 200).origin(0, 0).scale(0.5).screenScale(.all).child(card)
            }
            runtime.fontSmoothing = .off
            return runtime
        }
        let runtime = zoomed(1)
        let live = runtime.renderFrame(at: 0)
        let native = zoomed(3).renderFrame(at: 0)
        let paint = try runtime.paintSubtreeAtScale("card", scale: 3).get()
        #expect(paint.size.width == 180 && paint.size.height == 120)
        let pairs = Array(zip(paint.instances, paint.marks))
        let card = try #require(pairs.first { $0.1 == 1 && $0.0.params.y == KIND_RECT }?.0)
        #expect(card.rect == SIMD4<Float>(0, 0, 180, 120))
        #expect(abs(card.params.x - 6) < 1e-4)
        let segment = try #require(pairs.first { $0.1 == 2 && $0.0.params.y == KIND_SEGMENT }?.0)
        #expect(abs(segment.params.x * 2 - 6) < 1e-4)
        #expect(abs(segment.radii.z - segment.radii.x - 120) < 0.15)
        func height(_ frame: RenderFrame, mark: UInt32) -> Float {
            zip(frame.instances, frame.marks).compactMap { instance, id in
                id == mark && instance.params.y == KIND_GLYPH ? instance.rect.w : nil
            }.max() ?? 0
        }
        let desired = height(native, mark: 3)
        let inherited = height(paint.frame, mark: 3)
        let custom = height(paint.frame, mark: 4)
        #expect(abs(inherited - desired) <= 2)
        #expect(custom > 0 && inherited > custom * 1.5)
        let tag = try runtime.paintSubtreeAtScale("tag", scale: 3).get()
        #expect(abs(height(tag.frame, mark: 3) - desired) <= 2)
        #expect(runtime.renderFrame(at: 0.016).instances == live.instances)
    }

    @Test func isolationKeepsOwnTurnAndEffectWithoutAncestorOpacity() throws {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(200, 100)) { _, _ in
            el().sizeFull().opacity(0.5).rotate(-0.08)
                .child(el().key("turned").absolute(x: 70, y: 32).size(60, 20).rotate(.pi / 4)
                       .bg(.white).child(el().absolute(x: 8, y: 2).size(20, 8).effect(73)))
        }
        _ = runtime.renderFrame(at: 0)
        let paint = try runtime.paintSubtreeAtScale("turned", scale: 2).get()
        #expect(paint.size.width == 114 && paint.size.height == 114)
        let slot = try #require(paint.effectSlot(mark: 73))
        #expect(slot.opacity == 1)
        #expect(slot.rect.z == 40 && slot.rect.w == 16)
        #expect(paint.frame.clearColor == .zero)
    }
}

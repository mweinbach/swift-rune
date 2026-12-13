// crates/rune/src/runtime/paint/build/scaled_rect_tests.rs
import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Isolated window regions at a caller-selected pixel scale")
struct ScaledRectTests {
    private typealias Rect = SIMD4<Float>

    private func rect(mark: UInt32, in paint: ScaledPaint) throws -> RenderInstance {
        let index = paint.instances.indices.first {
            paint.marks.indices.contains($0) && paint.marks[$0] == mark && paint.instances[$0].params.y == KIND_RECT
        }
        return paint.instances[try #require(index)]
    }

    @Test func nativeMaterialAndItsClipFollowTheRegionAndItsHalo() throws {
        let rect = MotionRect(left: 24, top: 12, right: 60, bottom: 36)
        var material = MaterialDraw(id: 23, material: .glass, rect: rect)
        #if os(Linux)
        material.waylandBlurClip = Rect(-.infinity, 12, 56, 32)
        #endif
        let surface = SurfaceDraw(surface: NativeSurface(), rect: Rect(24, 12, 36, 24),
                                  clip: Rect(-.infinity, 12, 56, 32), fadeOrigin: SIMD2(26, 16))
        let full = RenderFrame(width: 48, height: 30, surfaces: [surface], materials: [material])
        let crop = ScaledPaint(frame: full, scale: 1, backdropPad: SIMD4(4, 2, 0, 0))
            .translated(dx: -20, dy: -8)
        let padded = try #require(crop.shiftedForPad(maxDimension: 64))
        #expect(full.materials[0].rect == rect)
        #expect(crop.frame.materials[0].rect == rect.offsetBy(Vec2(-20, -8)))
        #expect(padded.frame.materials[0].rect == rect.offsetBy(Vec2(-16, -6)))
        #expect(padded.frame.surfaces[0].rect == Rect(8, 6, 36, 24))
        #expect(padded.frame.surfaces[0].clip == Rect(-.infinity, 6, 40, 26))
        #expect(padded.frame.surfaces[0].fadeOrigin == SIMD2<Float>(10, 10))
        #if os(Linux)
        #expect(padded.frame.materials[0].waylandBlurClip == Rect(-.infinity, 6, 40, 26))
        #endif
    }

    @Test func rejectsUnbuiltInvalidAndOversizedCrops() {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(1440, 900), pixelScale: 1) { _, _ in el().sizeFull() }
        #expect(throws: SubtreeCaptureError.self) {
            try runtime.paintRectAtScale([0, 0, 240, 135], scale: 2).get()
        }
        _ = runtime.renderFrame(at: 0)
        for scale: Float in [0, -0.0, -1, .nan, .infinity, -.infinity] {
            #expect(throws: SubtreeCaptureError.self) {
                try runtime.paintRectAtScale([0, 0, 240, 135], scale: scale).get()
            }
        }
        for invalid: [Float] in [
            [], [1, 2], [1, 2, 3, 4, 5], [.nan, 0, 100, 100], [0, .nan, 100, 100],
            [0, 0, .nan, 100], [0, 0, 100, .nan], [.infinity, 0, 100, 100], [0, -.infinity, 100, 100],
            [0, 0, 0, 100], [0, 0, 100, 0], [0, 0, -10, 100], [0, 0, 100, -10],
            [.greatestFiniteMagnitude, 0, 10, 10], [0, 0, 0.01, 10]
        ] {
            #expect(throws: SubtreeCaptureError.self) { try runtime.paintRectAtScale(invalid, scale: 2).get() }
        }
        for factor: Float in [16, 8] {
            #expect(throws: SubtreeCaptureError.self) {
                try runtime.paintRectAtScale([0, 0, 1440, 900], scale: factor).get()
            }
        }
        #expect(runtime.pixelScale == 1)
    }

    @Test func macroCropRetainsAncestorClipsSiblingsAndGrayscaleGlyphs() throws {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(1440, 900), pixelScale: 1) { _, _ in
            let card: El<Void> = el().key("card").absolute(x: 10, y: 10).size(80, 40).rounded(4).mark(2)
                .bg(Color(r: 0, g: 0, b: 1)).child(text("Hi").font(TextStyle(size: 12)).color(.white))
            let toolbar: El<Void> = el().key("toolbar").absolute(x: 120, y: 40).size(200, 100)
                .clipSoft(0).mark(1).child(card)
                .child(el().key("clipped").absolute(x: 180, y: 10).size(60, 20)
                        .mark(3).bg(Color(r: 0.9, g: 0.2, b: 0.2)))
            let far: El<Void> = el().key("far").absolute(x: 1100, y: 700).size(120, 60)
                .mark(99).bg(Color(r: 1, g: 1, b: 0))
                .child(text("FarAway").font(TextStyle(size: 12)).color(.white))
            let disjoint: El<Void> = el().key("disjoint").absolute(x: 0, y: 0).size(40, 40).clipSoft(0)
                .child(el().size(1000, 1000).mark(88).bg(Color(r: 1, g: 0, b: 1)))
            return el().sizeFull().bg(Color(r: 0.05, g: 0.05, b: 0.08)).child(toolbar)
                .child(el().key("sibling").absolute(x: 180, y: 60).size(40, 30)
                        .mark(4).bg(Color(r: 0, g: 1, b: 0)))
                .child(far).child(disjoint)
        }
        runtime.fontSmoothing = .off
        let live = runtime.renderFrame(at: 0)
        let bytes = live.instances, marks = live.marks, frames = runtime.paintCount
        for scale: Float in [16, 8] {
            #expect(throws: SubtreeCaptureError.self) { try runtime.paintAtScale(scale).get() }
        }
        let paint = try runtime.paintRectAtScale(Rect(100, 30, 240, 135), scale: 16).get()
        #expect(paint.size.width == 3840 && paint.size.height == 2160)
        #expect(paint.scale == 16 && paint.grayscaleText)
        #expect(paint.marks.count == paint.instances.count)
        let card = try rect(mark: 2, in: paint)
        #expect(card.rect == [480, 320, 1280, 640])
        #expect(abs(card.radii.x - 64) < 0.5)
        #expect(card.clip == [320, 160, 3520, 1760])
        let clipped = try rect(mark: 3, in: paint)
        #expect(clipped.rect == [3200, 320, 960, 320])
        #expect(clipped.clip == card.clip)
        let sibling = try rect(mark: 4, in: paint)
        #expect(sibling.rect == [1280, 480, 640, 480])
        let glyphs = paint.instances.filter { $0.params.y == KIND_GLYPH && $0.rect.z > 0 && $0.rect.w > 0 }
        #expect(!glyphs.isEmpty)
        for g in glyphs {
            if g.radii.w <= 0 { #expect(g.radii.x == 0 && g.uv.z == 0 && g.uv.w == 0) }
            #expect((460...1780).contains(g.rect.x) && (300...980).contains(g.rect.y))
        }
        #expect(!paint.marks.contains(99) && !paint.marks.contains(88))
        #expect(runtime.pixelScale == 1 && runtime.paintCount == frames)
        #expect(runtime.instances(in: live) == bytes)
        #expect(runtime.marks(in: live) == marks)
    }

    @Test func zoomIsAppliedExactlyOnceAndTranslationPreservesSubpixels() throws {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(400, 200), pixelScale: 1) { _, cx in
            cx.zoom(2)
            return el().sizeFull().bg(Color(r: 0.05, g: 0.05, b: 0.08))
                .child(el().key("target").absolute(x: 50, y: 20).size(40, 30)
                    .mark(7).bg(Color(r: 0.1, g: 0.6, b: 0.9)))
        }
        _ = runtime.renderFrame(at: 0)
        #expect(runtime.zoom() == 2 && runtime.viewport == Vec2(200, 100))
        let whole = try runtime.paintAtScale(6).get()
        let full = try runtime.paintRectAtScale([0, 0, 400, 200], scale: 6).get()
        #expect(full.size.width == 1200 && full.size.height == 600)
        #expect(full.instances == whole.instances && full.marks == whole.marks)
        let target = runtime.toWindow([50, 20, 40, 30])
        #expect(target == [100, 40, 80, 60])
        let crop = try runtime.paintRectAtScale(target, scale: 6).get()
        #expect(crop.size.width == 240 && crop.size.height == 180)
        let targetBox = try rect(mark: 7, in: crop)
        #expect(targetBox.rect == [0, 0, 240, 180])
        let fractional = try runtime.paintRectAtScale([100.25, 39.75, 80, 60], scale: 6).get()
        let shifted = try rect(mark: 7, in: fractional)
        #expect(shifted.rect == [-0.75, 0.75, 240, 180])
    }

    @Test func outlineThatBleedsIntoTheTargetIsRetained() throws {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(400, 200), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.black)
                .child(el().absolute(x: 70, y: 50).size(22, 40).outline(width: 6, offset: 6, color: .white).mark(11))
                .child(el().absolute(x: 10, y: 50).size(22, 40).outline(width: 6, offset: 6, color: .white).mark(12))
        }
        _ = runtime.renderFrame(at: 0)
        let crop = try runtime.paintRectAtScale([100, 40, 120, 80], scale: 2).get()
        let ring = try rect(mark: 11, in: crop)
        #expect(ring.rect == [-84, -4, 92, 128] && ring.params.x > 0)
        #expect(!crop.marks.contains(12))
    }

    @Test func cropKeepsOnlyShadowsThatCanReachItsBounds() throws {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(500, 120), pixelScale: 1) { _, _ in
            let shadow = Shadow(x: 32, y: 0, blur: 6, spread: 2, color: .white)
            return el().sizeFull().bg(.black)
                .child(el().absolute(x: 84, y: 30).size(24, 24).shadow(shadow).mark(21))
                .child(el().absolute(x: 10, y: 30).size(24, 24).shadow(shadow).mark(22))
        }
        _ = runtime.renderFrame(at: 0)
        let crop = try runtime.paintRectAtScale([120, 20, 36, 48], scale: 3).get()
        let shadows = crop.instances.indices.filter { crop.instances[$0].params.y == KIND_SHADOW }
        #expect(shadows.count == 1)
        #expect(shadows.first.map { crop.marks[$0] } == 21)
        #expect(!crop.marks.contains(22))
    }

    @Test func visibleNonwrappingLineSurvivesOutsideItsLayoutBox() throws {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(420, 100), pixelScale: 1) { _, _ in
            let font = TextStyle(size: 15, family: .monospace, wrap: .wrap, wrapAnywhere: true)
            return el().sizeFull().bg(.black)
                .child(text(String(repeating: "0123456789", count: 5)).font(font).color(.white)
                    .absolute(x: 10, y: 20).w(80).lineLayouts([LineLayout(nowrap: true)]))
        }
        _ = runtime.renderFrame(at: 0)
        let crop = try runtime.paintRectAtScale([180, 10, 100, 50], scale: 2).get()
        let hasVisibleGlyph = crop.instances.contains {
            $0.params.y == KIND_GLYPH && $0.rect.x >= 0 && $0.rect.x < 200 && $0.rect.z > 0
        }
        #expect(hasVisibleGlyph)
    }

    @Test func editableOverflowUsesTheMountedLineClipInWholeAndCroppedPaint() throws {
        let initial = TextEdit(String(repeating: "0123456789", count: 5), multiline: true)
        let runtime = Runtime(state: initial, viewport: Vec2(420, 100), pixelScale: 1) { _, _ in
            let font = TextStyle(size: 15, family: .monospace, wrap: .wrap, wrapAnywhere: true)
            return el().sizeFull().bg(.black)
                .child(textInput(key: "code", \TextEdit.self).font(font).color(.white)
                    .absolute(x: 10, y: 20).size(80, 40).lineLayouts([LineLayout(nowrap: true)]))
        }
        func hasInk(_ frame: RenderFrame, at x: Float, width: Float) -> Bool {
            frame.instances.contains { glyph in
                glyph.params.y == KIND_GLYPH &&
                max(x, glyph.rect.x, glyph.clip.x) < min(x + width, glyph.rect.x + glyph.rect.z, glyph.clip.z)
            }
        }
        let live = runtime.renderFrame(at: 0)
        try #require(hasInk(live, at: 180, width: 100))
        let whole = try runtime.paintAtScale(2).get()
        let crop = try runtime.paintRectAtScale([180, 10, 100, 50], scale: 2).get()
        #expect(hasInk(whole.frame, at: 360, width: 200))
        #expect(hasInk(crop.frame, at: 0, width: 200))
    }
}

extension ScaledRectTests {
    fileprivate static func glassScene() -> Runtime<Int> {
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(320, 160), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.black)
                .child(el().absolute(x: 76, y: 40).size(24, 80).mark(10).bg(Color(r: 1, g: 0, b: 0)))
                .child(el().absolute(x: 100, y: 40).size(60, 80).mark(11).bg(Color(r: 0, g: 0, b: 0.25)))
                .child(el().absolute(x: 100, y: 40).size(60, 80).backdropBlur(6))
        }
        runtime.setSystemReducedTransparency(false)
        return runtime
    }

    @Test func haloIsBoundedByTheWindowAndOnlyRetainedForVisibleGlass() throws {
        let runtime = Self.glassScene()
        _ = runtime.renderFrame(at: 0)
        let crop = try runtime.paintRectAtScale([100, 40, 60, 80], scale: 2).get()
        #expect(crop.size.width == 120 && crop.size.height == 160)
        #expect(crop.backdropPad == [38, 38, 38, 38])
        #expect(crop.marks.contains(10))
        let padded = try #require(crop.shiftedForPad(maxDimension: 256))
        #expect(padded.size.width == 196 && padded.size.height == 236)
        let blue = try rect(mark: 11, in: padded)
        #expect(blue.rect == [38, 38, 120, 160])
        #expect(crop.shiftedForPad(maxDimension: 200) == nil)
        let insideWindow = try runtime.paintRectAtScale([0.5, 0, 319.5, 160], scale: 2).get()
        #expect(insideWindow.backdropPad == .zero)
        let elsewhere = try runtime.paintRectAtScale([165, 40, 30, 60], scale: 2).get()
        #expect(elsewhere.backdropPad == .zero)
        runtime.setSystemReducedTransparency(true)
        _ = runtime.renderFrame(at: 1)
        // Keep the source strip outside the paint walk's two-pixel
        // antialiasing margin as well as the visible crop.
        let solid = try runtime.paintRectAtScale([102, 40, 58, 80], scale: 2).get()
        #expect(solid.backdropPad == .zero)
        #expect(!solid.marks.contains(10))
    }

    @Test func attachmentsStayInsideTheDimensionAndByteLimits() {
        let huge = SIMD4<UInt32>(repeating: .max)
        let saturated = ScaledRegion.clampedPad(huge, size: [8192, 8192])
        #expect(saturated == .zero)
        let spare = ScaledRegion.clampedPad(huge, size: [8180, 8180])
        #expect(spare == SIMD4(repeating: 6))
        let axis = ScaledRegion.clampedPad([10, 0, 20, 0], size: [16371, 120])
        #expect(axis == [6, 0, 7, 0])
    }
}

#if canImport(Metal) || canImport(CRuneOffscreenGL)
@Suite("Window crops into caller-owned GPU targets", .serialized)
struct ScaledRectRendererTests {
    private final class CropCompositor: Compositor {
        typealias State = Int
        let first: GpuFrameTexture
        let second: GpuFrameTexture
        let rect: SIMD4<Float>
        let full: Bool
        var error: (any Error)?

        init(_ first: GpuFrameTexture, _ second: GpuFrameTexture, rect: SIMD4<Float>, full: Bool = false) {
            self.first = first
            self.second = second
            self.rect = rect
            self.full = full
        }

        func render(frame: CompositorFrame<Int>) {
            do {
                #if canImport(Metal)
                let a = first.metalTexture, b = second.metalTexture
                #else
                let current = try #require(frame.openGL)
                func target(_ t: GpuFrameTexture) -> OpenGLCompositorTarget {
                    OpenGLCompositorTarget(framebuffer: t.glFramebuffer,
                                           pixelSize: (t.width, t.height), resolve: current.resolve)
                }
                let a = target(first), b = target(second)
                #endif
                if full {
                    _ = try frame.drawUIAtScale(2, into: a)
                } else {
                    let high = try frame.paintRectAtScale(rect, scale: 16).get()
                    #expect(high.size.width == 960 && high.size.height == 480)
                    let size = try frame.drawUIRectAtScale(rect, scale: 4, into: a)
                    #expect(size.width == 240 && size.height == 120)
                }
                let painter = frame.paintFrame()
                let size = try painter.drawUIRectAtScale(rect, scale: 2, into: b)
                #expect(Int(size.width) == second.width && Int(size.height) == second.height)
                #expect(frame.uiDrawCount == 0)
                frame.drawUI()
            } catch { self.error = error }
        }
    }

    private func pixel(_ bytes: [UInt8], width: Int, x: Int, y: Int) -> [UInt8] {
        let i = 4 * (width * y + x)
        return Array(bytes[i..<(i + 4)])
    }

    @Test func bothCompositorAPIsPreserveTheOrdinaryWindowDraw() throws {
        guard let gpu = try? OffscreenGPURenderer() else { return }
        let device = try GpuFrameDevice(gpu)
        let high = try device.makeTexture(width: 240, height: 120, format: .rgba8Unorm,
                                          usage: [.renderAttachment, .copySrc])
        let low = try device.makeTexture(width: 120, height: 60, format: .rgba8Unorm,
                                         usage: [.renderAttachment, .copySrc])
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(1440, 900), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.black)
                .child(el().absolute(x: 100, y: 100).size(40, 20).clipSoft(0)
                       .child(el().size(80, 20).bg(Color(r: 1, g: 0, b: 0))))
                .child(el().absolute(x: 110, y: 105).size(10, 10).bg(Color(r: 0, g: 0, b: 1)))
                .child(el().absolute(x: 900, y: 600).size(100, 100).bg(Color(r: 0, g: 1, b: 0)))
        }
        let frame = runtime.renderFrame(at: 0)
        let compositor = CropCompositor(high, low, rect: [100, 100, 60, 30])
        let (window, draws) = try gpu.renderOffscreen(frame, compositor: AnyCompositor(compositor),
                                                      runtime: runtime, at: 0, dt: 0)
        if let error = compositor.error { throw error }
        #expect(draws == 1 && runtime.pixelScale == 1)
        #expect(window.pixel(x: 950, y: 650) == [0, 255, 0, 255])
        let a = try high.readRaw(), b = try low.readRaw()
        #expect(pixel(a, width: 240, x: 10, y: 10) == [255, 0, 0, 255])
        #expect(pixel(a, width: 240, x: 60, y: 40) == [0, 0, 255, 255])
        #expect(pixel(a, width: 240, x: 180, y: 40) == [0, 0, 0, 255])
        #expect(pixel(a, width: 240, x: 10, y: 100) == [0, 0, 0, 255])
        #expect(pixel(b, width: 120, x: 5, y: 5) == [255, 0, 0, 255])
        #expect(pixel(b, width: 120, x: 30, y: 20) == [0, 0, 255, 255])
        #expect(pixel(b, width: 120, x: 90, y: 20) == [0, 0, 0, 255])
    }

    @Test func glassSamplesOutsideTheLeftCropEdge() throws {
        guard let gpu = try? OffscreenGPURenderer() else { return }
        let device = try GpuFrameDevice(gpu)
        let full = try device.makeTexture(width: 640, height: 320, format: .rgba8Unorm,
                                          usage: [.renderAttachment, .copySrc])
        let crop = try device.makeTexture(width: 120, height: 160, format: .rgba8Unorm,
                                          usage: [.renderAttachment, .copySrc])
        let runtime = ScaledRectTests.glassScene()
        let frame = runtime.renderFrame(at: 0)
        let compositor = CropCompositor(full, crop, rect: [100, 40, 60, 80], full: true)
        _ = try gpu.renderOffscreen(frame, compositor: AnyCompositor(compositor), runtime: runtime, at: 0, dt: 0)
        if let error = compositor.error { throw error }
        let a = try full.readRaw(), b = try crop.readRaw()
        let fullEdge = pixel(a, width: 640, x: 202, y: 160)
        let cropEdge = pixel(b, width: 120, x: 2, y: 80)
        let fullInner = pixel(a, width: 640, x: 300, y: 160)
        let cropInner = pixel(b, width: 120, x: 100, y: 80)
        #expect(fullEdge[0] >= 40 && cropEdge[0] >= 40)
        #expect(cropInner[0] <= 10)
        for channel in 0..<4 {
            #expect(abs(Int(cropEdge[channel]) - Int(fullEdge[channel])) <= 20)
            #expect(abs(Int(cropInner[channel]) - Int(fullInner[channel])) <= 8)
        }
    }
}
#endif

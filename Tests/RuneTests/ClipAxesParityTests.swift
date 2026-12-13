import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Single-axis clips over CPU pixels, hit testing and exported commands")
struct ClipAxesParityTests {
    private func paint(_ width: Int, _ height: Int, _ scene: El<Void>) throws
        -> (RenderFrame, (Int, Int) -> UInt8) {
        let rt = Runtime<Void>(state: (), viewport: Vec2(Float(width), Float(height)), pixelScale: 1) { _, _ in
            scene
        }
        let frame = rt.renderFrame(at: 0)
        var boot = CpuBootScene(frame: frame)
        boot.clear = .zero
        var output = CpuBootTarget(width: width, height: height)
        _ = try CpuBoot.paint(boot, into: &output, threads: 1)
        let bytes = output.pixels
        return (frame, { x, y in bytes[(y * width + x) * 4 + 3] })
    }

    private func fill(_ frame: RenderFrame) throws -> RenderInstance {
        try #require(frame.instances.first { $0.params.y == KIND_RECT })
    }

    @Test func horizontalAndVerticalClipsKeepTheOpenAxis() throws {
        let first: El<Void> = el().absolute(x: -20, y: -10).size(120, 36).bg(.white)
        let row: El<Void> = el().absolute(x: 40, y: 40).size(80, 16).clipX().child(first)
        let (frame, alpha) = try paint(180, 100, el().size(180, 100).child(row))
        let horizontal = try fill(frame)
        #expect(horizontal.clip == SIMD4(40, NO_CLIP.y, 120, NO_CLIP.w))
        for y in [34, 48, 62] {
            #expect(alpha(30, y) == 0)
            #expect(alpha(130, y) == 0)
            #expect(alpha(80, y) == 255)
        }

        let second: El<Void> = el().absolute(x: -20, y: -15).size(100, 60).bg(.white)
        let column: El<Void> = el().absolute(x: 40, y: 40).size(40, 30).clipY().child(second)
        let (pixels, verticalAlpha) = try paint(160, 120, el().size(160, 120).child(column))
        let vertical = try fill(pixels)
        #expect(vertical.clip == SIMD4(NO_CLIP.x, 40, NO_CLIP.z, 70))
        #expect(verticalAlpha(25, 55) == 255)
        #expect(verticalAlpha(105, 55) == 255)
        #expect(verticalAlpha(60, 30) == 0)
        #expect(verticalAlpha(60, 80) == 0)
    }

    @Test func glyphOverflowKeepsVerticalBoundsAndAvoidsLayers() throws {
        let label: El<Void> = text("Égÿqpj overflowing single-line label")
            .font(TextStyle(size: 14, weight: 400, lineHeight: 10)).color(.white)
        let rt = Runtime<Void>(state: (), viewport: Vec2(200, 100), pixelScale: 1) { _, _ in
            el().size(200, 100).child(
                row().absolute(x: 16, y: 40).size(80, 10).clipFadeXLinear(0, 16).child(label))
        }
        let frame = rt.renderFrame(at: 0)
        #expect(!frame.instances.contains { $0.params.y == KIND_LAYER })
        let glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH }
        #expect(!glyphs.isEmpty)
        for glyph in glyphs {
            #expect(glyph.clip == SIMD4(16, NO_CLIP.y, 96, NO_CLIP.w))
            #expect(unpackFade(glyph.fade).width == SIMD4(0, 0, -16, 0))
        }
    }

    @Test func nestedEdgesKeepSlopeAndParentVerticalFade() throws {
        let sheet: El<Void> = el().absolute(x: -20, y: -15).size(160, 50).bg(.white)
        let band = el().absolute(x: 20, y: 30).size(100, 20).clipFadeXLinear(10, 20).child(sheet)
        let outer = el().absolute(x: 0, y: 10).size(200, 100)
            .clipFade(top: 12, bottom: 14).child(band)
        let (frame, alpha) = try paint(200, 120, el().size(200, 120).child(outer))
        let rect = try fill(frame)
        #expect(rect.clip == SIMD4(20, 10, 120, 110))
        #expect(unpackFade(rect.fade).width == SIMD4(-10, 12, -20, 14))
        for y in [30, 50, 70] { #expect(alpha(60, y) == 255) }
        #expect(alpha(110, 30) == alpha(110, 50))
        #expect((96...160).contains(Int(alpha(110, 50))))
        #expect(alpha(119, 50) < 20)
        #expect(alpha(120, 50) == 0)
    }

    @Test func secondInsetPreservesTheOuterRampOrigin() throws {
        let leaf: El<Void> = el().absolute(x: 10, y: 6).size(100, 8).clipX()
            .child(el().size(100, 8).bg(.white))
        let band = el().absolute(x: 20, y: 30).size(120, 20).clipFadeXLinear(0, 20).child(leaf)
        let outer = el().absolute(x: 0, y: 10).size(240, 120).clipSoft(0).child(band)
        let (frame, _) = try paint(240, 150, el().size(240, 150).child(outer))
        let rect = try fill(frame)
        #expect(rect.clip == SIMD4(30, 10, 130, 130))
        let decoded = unpackFade(rect.fade)
        #expect(abs(decoded.width.z + 20) < 0.1)
        #expect(abs(decoded.offset.z - 0.5) < 0.02)
    }

    @Test(arguments: [false, true])
    func rtlReversesBothRampTypes(linear: Bool) throws {
        let box: El<Void> = row().dir(.rtl).size(120, 20)
        let scoped = linear ? box.clipFadeXLinear(0, 16) : box.clipFadeXEdges(0, 16)
        let (frame, _) = try paint(120, 20, scoped.child(el().size(120, 20).bg(.white)))
        let rect = try fill(frame)
        #expect(unpackFade(rect.fade).width == SIMD4(linear ? -16 : 16, 0, 0, 0))
    }

    @Test func viewportScrollStillClipsVertically() throws {
        let pane: El<Void> = col().key("vp").absolute(x: 10, y: 20).size(100, 50).scroll()
            .clipFadeXLinear(0, 12).child(el().size(160, 120).shrink(0).bg(.white))
        let (frame, alpha) = try paint(200, 160, el().size(200, 160).child(pane))
        let rect = try fill(frame)
        #expect(rect.clip == SIMD4(10, 20, 110, 70))
        #expect(unpackFade(rect.fade).width.z == -12)
        #expect(alpha(50, 69) == 255)
        #expect(alpha(50, 72) == 0)
    }

    @Test(arguments: [false, true])
    func hitTestMatchesPaintedBounds(native: Bool) {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 120), pixelScale: 1) { _, _ in
            let button: El<Int> = el().key("target").absolute(x: -20, y: -30)
                .size(120, 80).onPress { count, tx in count += 1; tx.liveOnly() }
            let row = el().absolute(x: 40, y: 20).size(60, 16).clipX().child(button)
            return el().size(200, 120).child(el().absolute(x: 0, y: 20)
                .size(200, 60).clipSoft(0).child(row))
        }
        if native { _ = rt.renderFrame(at: 0) } else { _ = rt.frame(at: 0) }
        let samples = [Vec2(70, 48), Vec2(70, 30), Vec2(70, 70), Vec2(70, 15), Vec2(70, 85), Vec2(30, 48), Vec2(110, 48)]
        for (index, point) in samples.enumerated() {
            let time = Double(index + 1)
            rt.pointerDown(at: point, at: time)
            rt.pointerUp(at: point, at: time + 0.1)
            #expect(rt.state == min(3, index + 1))
        }
    }

    @Test func centralStripDoesNotNeedARoundedClipLayer() throws {
        let inner: El<Void> = el().absolute(x: 16, y: 20).size(88, 16).clipX()
            .child(el().size(88, 16).bg(.white))
        let (frame, _) = try paint(120, 60, el().size(120, 60).clipRounded(8).child(inner))
        #expect(!frame.instances.contains { $0.params.y == KIND_LAYER })
        let rect = try fill(frame)
        #expect(rect.clip == SIMD4(16, 0, 104, 60))
    }

    @Test(arguments: [false, true])
    func snapshotsClampTheOpenAxisToTheWindow(horizontal: Bool) throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(180, 100), pixelScale: 1) { _, _ in
            let pane: El<Void> = el().absolute(x: 40, y: 40).size(80, 16)
            let clipped = horizontal ? pane.clipX() : pane.clipY()
            return el().size(180, 100).child(clipped.child(el().size(80, 16).bg(.white)))
        }
        let commands = rt.frameSnapshot(at: 0).snapshot.commands
        var depth = 0
        var clips: [SIMD4<Float>] = []
        for command in commands {
            switch command {
            case .pushClip(let box): depth += 1; clips.append(box.rect)
            case .pushTransform, .pushOpacityGroup: depth += 1
            case .pop: depth -= 1
            default: break
            }
            #expect(depth >= 0)
        }
        #expect(depth == 0)
        #expect(clips.contains(horizontal ? SIMD4(40, 0, 80, 100) : SIMD4(0, 40, 180, 16)))
    }

    @Test func fadeWidthsAreFiniteAndZeroAlwaysPositive() throws {
        let base: El<Void> = el()
        let eased = try #require(base.clipFade(left: .nan, top: -.infinity,
            right: .infinity, bottom: -0.0).clipFade)
        #expect(eased == SIMD4(0, 0, 65_504, 0))
        let linear = try #require(base.clipFadeLinear(left: .nan, top: -.infinity,
            right: -0.0, bottom: .infinity).clipFade)
        #expect(linear == SIMD4(0, 0, 0, -65_504))
        for value in [eased.x, eased.y, eased.w, linear.x, linear.y, linear.z] {
            #expect(value.bitPattern == 0)
        }
    }
}

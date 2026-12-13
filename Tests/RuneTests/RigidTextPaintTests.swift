import Foundation
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Rigid translation in the native paint stream")
struct RigidTextPaintTests {
    @Test func textMotionSeparatesRasterThresholdAndPenMotion() {
        func glide(_ y: Float, scaling: Bool = false, rotated: Bool = false,
                   covered: Bool = false, gradient: Bool = false, outlines: Bool = true) -> TextPaintGlide {
            TextPaintGlide(left: -2.125, top: y, translating: true, scaling: scaling,
                           rotated: rotated, covered: covered, gradient: gradient,
                           directGlides: outlines, outlineGliding: outlines)
        }
        let g = glide(0.01)
        #expect(g.phase == Vec2(-0.125, 0.01))
        #expect(g.movingOutline)
        #expect(glide(0.01, outlines: false).phase == Vec2(-0.125, 0))
        #expect(glide(0.01, gradient: true).phase == Vec2(-0.125, 0))
        #expect(glide(0.01, gradient: true).offset == SIMD2(-0.125, 0.01))
        #expect(!glide(0.01, gradient: true).movingOutline)
        #expect(!glide(0.01, outlines: false).movingOutline)
        #expect(glide(0.01, scaling: true, outlines: false).movingOutline)
        #expect(glide(0.01, rotated: true).movingOutline)
        #expect(glide(0.01, rotated: true).phase == .zero)
        #expect(!glide(0.01, scaling: true, covered: true).movingOutline)
    }

    @Test func nonOutlineGPUSnapsScrollUnlessExplicitlyOverridden() throws {
        guard ScrollPixelSnap.parse(ProcessInfo.processInfo.environment["RUNE_SCROLL_PIXEL_SNAP"]) == nil else { return }
        for override in [nil, false, true] as [Bool?] {
            let runtime = Runtime<Void>(state: (), viewport: Vec2(240, 200), pixelScale: 1.5) { _, _ in
                col().key("scroll").size(240, 200).scrollY(stickBottom: false)
                    .children((0..<24).map { i -> El<Void> in
                        el().size(220, 26).shrink(0).bg(Color.white.alpha(i == 3 ? 0.85 : 0.2))
                    })
            }
            runtime.setSystemReducedMotion(false)
            runtime.setRendererKind(.gpu)
            runtime.setOutlineGliding(false)
            runtime.slice2State.scrollPixelSnapOverride = override
            _ = runtime.renderFrame(at: 0)
            var positions: [Float] = []
            for i in 1...14 {
                let t = Double(i) / 120
                runtime.wheel(WheelEvent(dx: 0, dy: -1.7), at: Vec2(120, 100), now: t)
                let frame = runtime.renderFrame(at: t)
                let row = try #require(frame.instances.first { $0.params.y == KIND_RECT && abs($0.fill.w - 0.85) < 0.02 })
                positions.append(row.rect.y)
            }
            #expect(Set(positions).count >= 8)
            let fractional = positions.contains { abs($0.rounded() - $0) > 0.001 }
            #expect(fractional == (override == false))
            #expect(runtime.paintKeepMismatches == 0)
        }
    }

    private func runtime(smoothing: FontSmoothing?, cpu: Bool = false,
                         outlineGliding: Bool = true) -> Runtime<Void> {
        let rt = Runtime<Void>(state: (), viewport: Vec2(220, 180), pixelScale: 1.5) { _, _ in
            col().key("scroll").size(220, 180).scrollY(stickBottom: false)
                .children((0..<20).map { i -> El<Void> in
                    let child: El<Void> = el().key("row\(i)").size(200, 24)
                        .bg(Color.white.alpha(i == 2 ? 0.85 : i == 3 ? 0.65 : 0.35))
                    guard i == 2, let smoothing else { return child }
                    #if os(Linux)
                    let family: FontFamily = .custom("DejaVu Sans")
                    #elseif os(Windows)
                    let family: FontFamily = .custom("Segoe UI")
                    #else
                    let family: FontFamily = .systemUI
                    #endif
                    let style = TextStyle(size: 13, family: family, fontSmoothing: smoothing)
                    return child.child(text("Smooth glide").font(style).color(.white))
                })
        }
        rt.setSystemReducedMotion(false)
        rt.setRendererKind(cpu ? .cpu : .gpu)
        if let smoothing { rt.setFontSmoothing(smoothing) }
        rt.setOutlineGliding(outlineGliding)
        if !cpu { rt.textSystem.outlineRendererSupport = { _ in (true, false) } }
        return rt
    }

    private func top(_ frame: borrowing RenderFrame, alpha: Float) throws -> Float {
        let draw = try #require(frame.instances.first { $0.params.y == KIND_RECT && abs($0.fill.w - alpha) < 1e-4 })
        return draw.rect.y
    }

    @Test func fractionalTravelPreservesPitchAndLandsOnPixels() throws {
        let rt = runtime(smoothing: nil)
        var frame = rt.renderFrame(at: 0)
        var last = try top(frame, alpha: 0.85)
        let pitch = try top(frame, alpha: 0.65) - last
        #expect(last == last.rounded())
        for step in 1...12 {
            let time = Double(step) / 160
            rt.wheel(WheelEvent(dx: 0, dy: -0.22), at: Vec2(100, 100), now: time)
            frame = rt.renderFrame(at: time)
            let next = try top(frame, alpha: 0.85)
            #expect(abs(try top(frame, alpha: 0.65) - next - pitch) < 1e-4)
            #expect(last - next > 0.15 && last - next < 0.65)
            last = next
        }
        for step in 1...45 { frame = rt.renderFrame(at: 12 / 160 + Double(step) / 120) }
        let y = try top(frame, alpha: 0.85)
        #expect(y == y.rounded())
    }

    #if os(Linux) || os(Windows) || canImport(CoreText)
    @Test func outlinePenFollowsTheFractionalRowThenReturnsToMasks() throws {
        let rt = runtime(smoothing: .windfoil)
        var frame = rt.renderFrame(at: 0)
        let resting = frame.instances.filter { $0.params.y == KIND_GLYPH }
        #expect(!resting.isEmpty)
        #expect(resting.allSatisfy { $0.radii.w == 0 })
        var prev: (pen: Float, top: Float)?
        var sawUnquantized = false
        for step in 1...9 {
            let time = Double(step) / 160
            rt.wheel(WheelEvent(dx: 0, dy: -0.22), at: Vec2(100, 90), now: time)
            frame = rt.renderFrame(at: time)
            let y = try top(frame, alpha: 0.85)
            if abs(y - y.rounded()) < 1 / 256 { continue }
            let glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH }
            let pen = try #require(glyphs.first).radii.y
            #expect(glyphs.allSatisfy { $0.radii.w > 0 })
            if abs(pen * 4 - (pen * 4).rounded()) > 0.05 { sawUnquantized = true }
            if let prev { #expect(abs((pen - prev.pen) - (y - prev.top)) < 1e-3) }
            prev = (pen, y)
        }
        #expect(sawUnquantized)
        for step in 1...45 { frame = rt.renderFrame(at: 9 / 160 + Double(step) / 120) }
        let landed = frame.instances.filter { $0.params.y == KIND_GLYPH }
        #expect(!landed.isEmpty)
        #expect(landed.allSatisfy { $0.radii.w == 0 })
    }

    @Test func classicAndConstrainedTiersKeepAtlasMasks() throws {
        for (smoothing, cpu, outlines) in [(FontSmoothing.on, false, true), (.windfoil, false, false), (.windfoil, true, true)] {
            let rt = runtime(smoothing: smoothing, cpu: cpu, outlineGliding: outlines)
            _ = rt.renderFrame(at: 0)
            for step in 1...9 {
                let time = Double(step) / 160
                rt.wheel(WheelEvent(dx: 0, dy: -0.22), at: Vec2(100, 90), now: time)
                let frame = rt.renderFrame(at: time)
                let y = try top(frame, alpha: 0.85)
                if cpu || !outlines { #expect(y == y.rounded()) }
                let glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH }
                #expect(!glyphs.isEmpty)
                #expect(glyphs.allSatisfy { $0.radii.w == 0 })
            }
        }
    }
    #endif
}

import Foundation
import Testing
@testable import Rune

// Upstream 3d3438bcd: rune-core `gradient_tests.rs` and rune `runtime/tests/text_gradient.rs`.

private let red = Color(r: 1, g: 0, b: 0, a: 1)
private let green = Color(r: 0, g: 1, b: 0, a: 1)
private let blue = Color(r: 0, g: 0, b: 1, a: 1)

/// Byte offsets of red / green / blue / alpha in a `CpuBootTarget` pixel.
private func cpuChannelOrder() throws -> (r: Int, g: Int, b: Int, a: Int) {
    let scene = CpuBootScene(instances: [RenderInstance(rect: SIMD4(0, 0, 2, 2), fill: SIMD4(1, 0, 0, 1),
                                                        params: SIMD4(0, KIND_RECT, 0, 1), clip: NO_CLIP)],
                             size: (2, 2))
    var t = CpuBootTarget(width: 2, height: 2)
    _ = try CpuBoot.paint(scene, into: &t, threads: 1)
    let px = Array(t.pixels[0..<4])
    let r = px.firstIndex(of: 255) ?? 2
    // BGRA (`cpu_boot::Target`) or RGBA.
    return r == 2 ? (2, 1, 0, 3) : (0, 1, 2, 3)
}

@MainActor
private func renderCPU<State>(_ rt: Runtime<State>, _ frame: RenderFrame, w: Int, h: Int) throws -> [UInt8] {
    var scene = CpuBootScene(frame: frame)
    scene.clear = .zero
    var target = CpuBootTarget(width: w, height: h)
    _ = try CpuBoot.paint(scene, into: &target, threads: 1)
    return target.pixels
}

@Suite("Sync3355 graphics: TextGradient core (gradient_tests.rs)")
struct Sync3355GraphicsTextGradientCoreTests {
    @Test("normalization sorts, clamps, caps, and rejects invalid input")
    func normalizationSortsClampsCapsAndRejectsInvalid() {
        #expect(TextGradient.linear(0, []).isEmpty)
        #expect(TextGradient.linear(.nan, [(0, red), (1, blue)]).isEmpty)
        #expect(TextGradient.linear(.infinity, [(0, red), (1, blue)]).isEmpty)
        #expect(TextGradient.linear(0, [(.nan, red)]).isEmpty)

        let single = TextGradient.linear(0, [(0.3, red)])
        #expect(single.stops == [.init(0, red), .init(1, red)])

        let unsorted = TextGradient.linear(0, [(1.5, blue), (-0.2, red), (.nan, green), (0.5, green)])
        #expect(unsorted.stops == [.init(0, red), .init(0.5, green), .init(1, blue)])

        let many = (0..<24).map { (Float($0) / 23, red) }
        #expect(TextGradient.linear(0, many).stops.count == maxGradientStops)
        #expect(TextGradient.maxStops == 16)
    }

    @Test("CSS angle conventions match to top, to right, and to bottom")
    func cssAngleConventions() {
        let bounds = SIMD4<Float>(10, 20, 100, 40)
        let toTop = TextGradient.linear(0, [(0, red), (0.5, green), (1, blue)])
        let bottom = toTop.sampleBox(SIMD2(60, 60), bounds: bounds, srgb: false)
        let mid = toTop.sampleBox(SIMD2(60, 40), bounds: bounds, srgb: false)
        let top = toTop.sampleBox(SIMD2(60, 20), bounds: bounds, srgb: false)
        #expect(abs(bottom.x - 1) < 1e-4 && abs(bottom.z) < 1e-4)
        #expect(abs(mid.y - 1) < 1e-4)
        #expect(abs(top.z - 1) < 1e-4 && abs(top.x) < 1e-4)

        let horiz = TextGradient.horizontal(red, blue)
        #expect(abs(horiz.angle - .pi / 2) < 1e-6)
        let left = horiz.sampleBox(SIMD2(10, 40), bounds: bounds, srgb: false)
        let right = horiz.sampleBox(SIMD2(110, 40), bounds: bounds, srgb: false)
        #expect(abs(left.x - 1) < 1e-4 && abs(left.z) < 1e-4)
        #expect(abs(right.z - 1) < 1e-4 && abs(right.x) < 1e-4)

        let vert = TextGradient.vertical(red, blue)
        #expect(abs(vert.angle - .pi) < 1e-6)
        #expect(abs(vert.sampleBox(SIMD2(60, 20), bounds: bounds, srgb: false).x - 1) < 1e-4)
        #expect(abs(vert.sampleBox(SIMD2(60, 60), bounds: bounds, srgb: false).z - 1) < 1e-4)

        let deg = TextGradient.linearDeg(90, [(0, red), (1, blue)])
        #expect(deg.sampleBox(SIMD2(10, 40), bounds: bounds, srgb: true) == horiz.sampleBox(SIMD2(10, 40), bounds: bounds, srgb: true))
    }

    @Test("mirrorX reverses a horizontal ramp and hash matches equality")
    func mirrorXAndHash() {
        var g = TextGradient.horizontal(red, blue)
        g.mirrorX()
        let bounds = SIMD4<Float>(0, 0, 100, 20)
        let left = g.sampleBox(SIMD2(0, 10), bounds: bounds, srgb: false)
        let right = g.sampleBox(SIMD2(100, 10), bounds: bounds, srgb: false)
        #expect(abs(left.z - 1) < 1e-4 && abs(left.x) < 1e-4)
        #expect(abs(right.x - 1) < 1e-4 && abs(right.z) < 1e-4)

        let a = TextGradient.linear(-0.0, [(-0.0, red), (1, blue)])
        let b = TextGradient.linear(0, [(0, red), (1, blue)])
        #expect(a == b)
        #expect(a.hashValue == b.hashValue)
        #expect(a.stableHash == b.stableHash)
    }

    @Test("premultiplied transparent stop interpolates without a dark fringe")
    func premultipliedTransparentStop() {
        let g = TextGradient.horizontal(red, blue.alpha(0))
        let mid = g.sample(0.5, srgb: false)
        #expect(abs(mid.x - 0.5) < 1e-5)
        #expect(abs(mid.y) < 1e-5)
        #expect(abs(mid.z) < 1e-5)
        #expect(abs(mid.w - 0.5) < 1e-5)
    }
}

@Suite("Sync3355 graphics: El.textGradient runtime (text_gradient.rs)")
struct Sync3355GraphicsTextGradientRuntimeTests {
    @Test("text_gradient builder keeps plain text state empty and clears cleanly")
    func builderKeepsPlainEmptyAndClears() {
        let plain: El<Void> = text("plain")
        #expect(plain.runtimeExtraCount == 0)
        #expect(!plain.hasTextGradient)

        let noop: El<Void> = text("noop")
            .textGradient(.linear(0, []))
            .textGradient(.linear(.nan, [(0, red), (1, blue)]))
        #expect(noop.runtimeExtraCount == 0)
        #expect(!noop.hasTextGradient)

        var styled: El<Void> = text("Headline").textGradient(.horizontal(red, blue))
        #expect(styled.hasTextGradient)
        styled.setTextGradient(nil)
        #expect(!styled.hasTextGradient)

        let box: El<Void> = el().textGradient(.horizontal(red, blue))
        #expect(!box.hasTextGradient)
        #expect(box.runtimeExtraCount == 0)

        var rtl: El<Void> = text("rtl").textGradient(.horizontal(red, blue))
        rtl.mirrorTextGradientX()
        #expect(abs((rtl.textGradientSpec?.angle ?? 0) + .pi / 2) < 1e-6)
    }

    @Test("horizontal gradient CPU pixels span the text with a transparent background")
    @MainActor
    func horizontalGradientCpuPixels() throws {
        let (w, h) = (260, 90)
        let rt = Runtime<Void>(state: (), viewport: Vec2(Float(w), Float(h)), pixelScale: 1) { _, _ in
            col().p(20).child(
                text("HHHHHH").key("g").font(TextStyle(size: 36, weight: 700)).textGradient(.horizontal(red, blue))
            )
        }
        rt.setSrgbBlend(true)
        let frame = rt.renderFrame(at: 0)
        let imgs = frame.instances.filter { $0.params.y == KIND_IMAGE }
        #expect(imgs.count == 6, "expected 6 gradient glyph KIND_IMAGE instances, got \(imgs.count)")
        #expect(frame.instances.filter { $0.params.y == KIND_GLYPH }.isEmpty, "gradient text fills should not emit flat KIND_GLYPH")
        guard !imgs.isEmpty else { return }
        let minX = imgs.map(\.rect.x).min()!
        let maxX = imgs.map { $0.rect.x + $0.rect.z }.max()!

        let px = try renderCPU(rt, frame, w: w, h: h)
        let ch = try cpuChannelOrder()
        var (leftRed, rightBlue, corner) = (0, 0, 0)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let (r, g, b, a) = (px[i + ch.r], px[i + ch.g], px[i + ch.b], px[i + ch.a])
                if (y < 10 || x < 10) && a > 0 { corner += 1 }
                if a > 180 {
                    if Float(x) < minX + (maxX - minX) * 0.25 && r > 150 && b < 100 && g < 40 { leftRed += 1 }
                    if Float(x) > minX + (maxX - minX) * 0.75 && b > 150 && r < 100 && g < 40 { rightBlue += 1 }
                }
            }
        }
        #expect(corner == 0, "pixels outside glyph contours must remain transparent")
        #expect(leftRed > 40, "start of horizontal gradient run must be predominantly red (got \(leftRed))")
        #expect(rightBlue > 40, "end of horizontal gradient run must be predominantly blue (got \(rightBlue))")
    }

    @Test("vertical to-top three-stop gradient changes within each glyph")
    @MainActor
    func verticalToTopThreeStop() throws {
        let (w, h) = (180, 130)
        let stops: [(Float, Color)] = [(0, Color.hex("#7521F3")!), (0.5, Color.hex("#2E66FE")!), (1, Color.hex("#0BD6FF")!)]
        let rt = Runtime<Void>(state: (), viewport: Vec2(Float(w), Float(h)), pixelScale: 1) { _, _ in
            col().p(20).child(text("HH").key("headline").font(TextStyle(size: 64, weight: 700)).textGradient(.linear(0, stops)))
        }
        rt.setSrgbBlend(true)
        let frame = rt.renderFrame(at: 0)
        let imgs = frame.instances.filter { $0.params.y == KIND_IMAGE }
        #expect(imgs.count == 2)
        guard !imgs.isEmpty else { return }
        let minY = imgs.map(\.rect.y).min()!
        let maxY = imgs.map { $0.rect.y + $0.rect.w }.max()!
        let topCut = minY + (maxY - minY) * 0.30
        let botCut = minY + (maxY - minY) * 0.70
        let px = try renderCPU(rt, frame, w: w, h: h)
        let ch = try cpuChannelOrder()
        var (topR, topG, topN, botR, botG, botN) = (0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                guard px[i + ch.a] >= 220 else { continue }
                if Float(y) < topCut {
                    topR += Double(px[i + ch.r]); topG += Double(px[i + ch.g]); topN += 1
                } else if Float(y) > botCut {
                    botR += Double(px[i + ch.r]); botG += Double(px[i + ch.g]); botN += 1
                }
            }
        }
        #expect(topN > 30 && botN > 30, "expected solid glyph pixels in top (\(topN)) and bottom (\(botN)) bands")
        guard topN > 0, botN > 0 else { return }
        #expect(topG / topN > botG / botN + 40, "to-top gradient must transition toward cyan green at top")
        #expect(botR / botN > topR / topN + 25, "to-top gradient must transition toward purple red at bottom")
    }

    @Test("composes with text stroke, shadow, opacity, and span colours")
    @MainActor
    func composesWithStrokeShadowOpacityAndSpans() {
        let rt = Runtime<Void>(state: (), viewport: Vec2(200, 140), pixelScale: 1) { _, _ in
            col().p(30).child(
                text("AB").key("combo").font(TextStyle(size: 36, weight: 700)).opacity(0.6)
                    .textGradient(.horizontal(red, blue))
                    .textStroke(3, green)
                    .textShadow(8, 6, 0, .white)
            )
        }
        rt.setSrgbBlend(true)
        let frame = rt.renderFrame(at: 0)
        let imgs = frame.instances.filter { $0.params.y == KIND_IMAGE }
        let glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH }
        #expect(imgs.count == 2, "both glyphs emit KIND_IMAGE gradient fills")
        #expect(glyphs.count == 4, "expected 2 shadow + 2 stroke glyph instances, got \(glyphs.count)")
        #expect(imgs.allSatisfy { $0.fill.w > 0 })
        let lastStroke = frame.instances.lastIndex { $0.params.y == KIND_GLYPH && $0.fill.y > 0.2 && $0.fill.x < 0.05 && $0.fill.z < 0.05 }
        let firstGrad = frame.instances.firstIndex { $0.params.y == KIND_IMAGE }
        #expect(lastStroke != nil && firstGrad != nil && firstGrad! > lastStroke!, "gradient fill must draw over text_stroke")
    }

    @Test("gradient glyph cache enforces limits and reuses entries across translation")
    @MainActor
    func cacheLimitsAndTranslationReuse() {
        let rt = Runtime<Float>(state: 0, viewport: Vec2(200, 140), pixelScale: 1) { dy, _ in
            col().p(16).child(
                text("ABCD").key("moved").offset(0, dy).font(TextStyle(size: 28, weight: 700)).textGradient(.horizontal(red, blue))
            )
        }
        rt.setSrgbBlend(true)
        _ = rt.renderFrame(at: 0)
        let cache = rt.textFx.gradientGlyphs
        let initialEntries = cache.count
        let initialBytes = cache.bytes
        #expect(initialEntries == 4, "4 glyphs cached on first frame")
        #expect(initialBytes > 0)

        rt.update { dy, _ in dy = 24 }
        let moved = rt.renderFrame(at: 1.0 / 60.0)
        #expect(moved.instances.filter { $0.params.y == KIND_IMAGE }.count == 4)
        #expect(cache.count == initialEntries, "whole-pixel shift must hit the gradient glyph cache")
        #expect(cache.bytes == initialBytes)

        cache.setLimits(2, .max)
        #expect(cache.count <= 2)
        cache.setLimits(16, 1)
        #expect(cache.count == 0)
        #expect(cache.bytes == 0)
    }

    @Test("CSS export emits background-clip text linear gradient")
    func cssExport() {
        let node: El<Void> = text("Hero").font(TextStyle(size: 32, weight: 700)).textGradient(.horizontal(red, blue))
        var decls: [HTMLCSSExporter.Decl] = []
        HTMLCSSExporter.text(node, into: &decls)
        #expect(decls.contains { $0.property == "background-image" && $0.value.hasPrefix("linear-gradient(90deg,") })
        #expect(decls.contains { $0.property == "background-clip" && $0.value == "text" })
        #expect(decls.contains { $0.property == "-webkit-background-clip" && $0.value == "text" })
        #expect(decls.contains { $0.property == "-webkit-text-fill-color" && $0.value == "transparent" })
    }
}

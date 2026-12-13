// crates/rune/src/render/layers/drop_shadow_tests.rs
import Foundation
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Alpha-cast shadow pixels, order and cache validity", .serialized)
struct DropShadowRendererTests {
    private func renderer() throws -> OffscreenGPURenderer? {
        do { return try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return nil }
    }

    private func disc(_ size: Int, radius: Float) -> (Pixels, [Float]) {
        var rgba = [UInt8](repeating: 0, count: 4 * size * size)
        var alpha = [Float](repeating: 0, count: size * size)
        for y in 0..<size {
            for x in 0..<size {
                let dx = Float(x) + 0.5 - Float(size) * 0.5
                let dy = Float(y) + 0.5 - Float(size) * 0.5
                if dx * dx + dy * dy <= radius * radius {
                    rgba[4 * (y * size + x) + 3] = 255
                    alpha[y * size + x] = 1
                }
            }
        }
        let pixels = Pixels()
        pixels.set(width: UInt32(size), height: UInt32(size), rgba: rgba)
        return (pixels, alpha)
    }

    /// Independent full-resolution separable convolution, zero outside the source.
    private func gaussian(_ alpha: [Float]) -> [Float] {
        let weights = (-24...24).map { expf(-Float($0 * $0) / 128) }
        let sum = weights.reduce(0, +)
        var a = [Float](repeating: 0, count: 320 * 320)
        for y in 0..<200 {
            for x in 0..<200 {
                a[(y + 58) * 320 + x + 60] = alpha[y * 200 + x]
            }
        }
        for axis in [1, 320] {
            var output = [Float](repeating: 0, count: a.count)
            for y in 34..<282 {
                for x in 36..<284 {
                    let index = y * 320 + x
                    var pixel: Float = 0
                    for i in -24...24 { pixel += a[index + i * axis] * weights[i + 24] }
                    output[index] = pixel / sum
                }
            }
            a = output
        }
        return a
    }

    @Test func discMatchesFullResolutionGaussianAndZoomSettles() throws {
        guard let renderer = try renderer() else { return }
        let (pixels, alpha) = disc(200, radius: 80)
        let rt = Runtime(state: (), viewport: Vec2(320, 320), pixelScale: 1) { _, _ in
            el().size(320, 320).bg(.white).child(
                el().absolute(x: 60, y: 50).size(200, 200).pixels(pixels)
                    .dropShadow(x: 0, y: 8, blur: 16, color: .black.alpha(0.5)))
        }
        let frame = rt.renderFrame(at: 0)
        let image = try renderer.renderOffscreen(frame)
        #expect(image.pixel(x: 64, y: 54) == SIMD4(repeating: 255))
        let reference = gaussian(alpha)
        var maxError = 0
        var seen = 0
        for y in 0..<320 {
            for x in 0..<320 {
                if hypotf(Float(x) + 0.5 - 160, Float(y) + 0.5 - 150) <= 81 { continue }
                let shadow = 0.5 * reference[y * 320 + x]
                if shadow > 0.1 { seen += 1 }
                let expected = Int(((1 - shadow) * 255).rounded())
                let got = image.pixel(x: x, y: y)
                for channel in 0..<3 { maxError = max(maxError, abs(expected - Int(got[channel]))) }
            }
        }
        #expect(seen > 500)
        #expect(maxError <= 3)

        let zoom = Live<Float>(1)
        let scaled = Runtime(state: (), viewport: Vec2(480, 480), pixelScale: 1) { _, _ in
            el().size(480, 480).bg(.white).child(
                el().absolute(x: 40, y: 20).size(200, 200).origin(0, 0).liveScale(zoom.binding)
                    .pixels(pixels).dropShadow(x: 0, y: 8, blur: 16, color: .black.alpha(0.5)))
        }
        _ = scaled.renderFrame(at: 0)
        zoom.set(2)
        let active = scaled.renderFrame(at: 1 / 60)
        let shadow = try #require(active.layerDropShadows.first?.shadows.first)
        #expect(abs(shadow.offsetPx.y - 16) < 0.001)
        #expect(abs(shadow.sigmaPx - 16) < 0.001)
        let first = try renderer.renderOffscreen(active)
        for i in 2...30 { _ = scaled.renderFrame(at: Double(i) / 60) }
        let final = try renderer.renderOffscreen(scaled.renderFrame(at: 31 / 60))
        var difference = 0
        for i in first.rgba.indices {
            difference = max(difference, abs(Int(first.rgba[i]) - Int(final.rgba[i])))
        }
        #expect(difference <= 2)
    }

    @Test func overlappingSigmasRetainTheFinalWideShadow() throws {
        guard let renderer = try renderer() else { return }
        let (pixels, _) = disc(200, radius: 80)
        let rt = Runtime(state: (), viewport: Vec2(320, 320), pixelScale: 1) { _, _ in
            var item: El<Void> = el().absolute(x: 60, y: 60).size(200, 200).pixels(pixels).opacity(0.8)
            for i in 1...5 {
                item = item.dropShadow(x: 0, y: 0, blur: Float(i * 2), color: .black.alpha(0.05))
            }
            item = item.dropShadow(x: 0, y: 10, blur: 40, color: .black.alpha(0.8))
            return el().size(320, 320).bg(.white).child(item)
        }
        let frame = rt.renderFrame(at: 0)
        let image = try renderer.renderOffscreen(frame)
        let stats = renderer.dropShadowStats()
        #expect(stats.cacheMisses == 6)
        #expect(stats.accumulationPasses == 2)
        #expect(image.pixel(x: 160, y: 275).x < 245)
        let repeated = try renderer.renderOffscreen(rt.renderFrame(at: 1 / 60))
        #expect(repeated == image)
        #expect(renderer.dropShadowStats().cacheMisses == 6)
        #expect(renderer.dropShadowStats().cacheHits == 6)
    }

    @Test func nestedHaloIncludesAllThreeSilhouettes() throws {
        guard let renderer = try renderer() else { return }
        let rt = Runtime(state: (), viewport: Vec2(360, 360), pixelScale: 1) { _, _ in
            let child: El<Void> = el().key("child").absolute(x: 10, y: 10).size(60, 60).bg(.black)
                .dropShadow(x: 110, y: 0, blur: 8, color: Color(r: 1, g: 0, b: 0))
            let parent: El<Void> = el().key("parent").absolute(x: 0, y: 0).size(80, 80)
                .dropShadow(x: 0, y: 60, blur: 8, color: Color(r: 0, g: 0, b: 1)).child(child)
            let grand: El<Void> = el().key("grand").absolute(x: 40, y: 40).size(80, 80)
                .dropShadow(x: 0, y: 70, blur: 8, color: Color(r: 0, g: 1, b: 0)).child(parent)
            return el().size(360, 360).bg(.white).child(grand)
        }
        let frame = rt.renderFrame(at: 0)
        #expect(frame.layerDropShadows.count == 3)
        let image = try renderer.renderOffscreen(frame)
        let red = image.pixel(x: 190, y: 80)
        let blue = image.pixel(x: 190, y: 140)
        let green = image.pixel(x: 190, y: 210)
        #expect(red.x > 240 && red.y < 15 && red.z < 15)
        #expect(blue.x < 15 && blue.y < 15 && blue.z > 240)
        #expect(green.x < 15 && green.y > 240 && green.z < 15)
    }

    @Test func liveBoardReusesAllTwentyBlurredMasksAtIntegerAndFractionalOffsets() throws {
        guard let renderer = try renderer() else { return }
        let (pixels, _) = disc(64, radius: 24)
        let pan = Live<Vec2>(.zero)
        let rt = Runtime(state: (), viewport: Vec2(960, 720), pixelScale: 1) { _, _ in
            var board: El<Void> = el().size(960, 720).liveOffset(pan.binding)
            for i in 0..<20 {
                var card: El<Void> = el().absolute(x: 20 + Float(i % 5) * 120, y: 20 + Float(i / 5) * 100)
                    .size(300, 300).pixels(pixels)
                    .dropShadow(x: 0, y: 6, blur: 12, color: .black.alpha(0.45))
                if i.isMultiple(of: 2) {
                    card = card.child(el().absolute(x: 40, y: 40).size(120, 120).opacity(0.6)
                        .child(el().absolute(x: 0, y: 0).size(60, 60).bg(.black.alpha(0.5)))
                        .child(el().absolute(x: 40, y: 40).size(60, 60).bg(.black.alpha(0.5))))
                }
                board = board.child(card)
            }
            return el().size(960, 720).bg(.white).child(board)
        }
        let frame = rt.renderFrame(at: 0)
        #expect(!rt.isAnimating)
        #expect(frame.layerDropShadows.count == 20)
        #expect(frame.instances.filter { $0.params.y == KIND_LAYER_END }.count >= 30)
        _ = try renderer.renderOffscreen(frame)
        let initial = renderer.dropShadowStats()
        #expect(initial.cacheMisses > 0 && initial.blurPassesEncoded > 0)
        for (i, delta) in [Vec2(12, 8), Vec2(19.5, 14.25), Vec2(31, 22)].enumerated() {
            let before = renderer.dropShadowStats()
            pan.set(delta)
            let next = rt.renderFrame(at: Double(i + 1) / 60)
            _ = try renderer.renderOffscreen(next)
            let after = renderer.dropShadowStats()
            #expect(after.cacheMisses == before.cacheMisses)
            #expect(after.blurPassesEncoded == before.blurPassesEncoded)
            #expect(after.cacheHits - before.cacheHits == 20)
        }
    }

    @Test func movingTheChildInvalidatesOnlyParentChangingSigmasInvalidatesBoth() throws {
        guard let renderer = try renderer() else { return }
        struct Model { var dx: Float = 0; var blur: Float = 12 }
        let pan = Live<Vec2>(.zero)
        let rt = Runtime(state: Model(), viewport: Vec2(480, 480), pixelScale: 1) { s, _ in
            let child: El<Model> = el().key("child").absolute(x: 20 + s.dx, y: 20)
                .size(80, 80).bg(.black).dropShadow(x: 12, y: 16, blur: s.blur, color: .black.alpha(0.5))
            let parent: El<Model> = el().key("parent").absolute(x: 60, y: 60)
                .size(160, 160).dropShadow(x: 0, y: 8, blur: 12, color: .black.alpha(0.45)).child(child)
            return el().size(480, 480).bg(.white).child(el().size(480, 480).liveOffset(pan.binding).child(parent))
        }
        let frame = rt.renderFrame(at: 0)
        #expect(frame.layerDropShadows.count == 2)
        _ = try renderer.renderOffscreen(frame)
        #expect(renderer.dropShadowStats().cacheMisses == 2)
        #expect(renderer.dropShadowStats().cacheHits == 0)
        for (i, delta) in [Vec2(14, 10), Vec2(23.5, 17.25), Vec2(36, 28)].enumerated() {
            let before = renderer.dropShadowStats()
            pan.set(delta)
            _ = try renderer.renderOffscreen(rt.renderFrame(at: Double(i + 1) / 60))
            let after = renderer.dropShadowStats()
            #expect(after.cacheMisses == before.cacheMisses)
            #expect(after.blurPassesEncoded == before.blurPassesEncoded)
            #expect(after.cacheHits - before.cacheHits == 2)
        }
        let previous = renderer.dropShadowStats()
        rt.update(at: 4 / 60) { s, tx in s.dx = 12; tx.instant() }
        _ = try renderer.renderOffscreen(rt.renderFrame(at: 4 / 60))
        let moved = renderer.dropShadowStats()
        #expect(moved.cacheMisses - previous.cacheMisses == 1)
        #expect(moved.cacheHits - previous.cacheHits == 1)
        rt.update(at: 5 / 60) { s, tx in s.blur = 24; tx.instant() }
        _ = try renderer.renderOffscreen(rt.renderFrame(at: 5 / 60))
        #expect(renderer.dropShadowStats().cacheMisses - moved.cacheMisses == 2)
    }
}

#if canImport(Metal) && canImport(QuartzCore)
@preconcurrency import Metal

extension DropShadowRendererTests {
    @Test func abandonedCommandsNeverPublishAnUnreadableMask() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try MetalRenderer(device: device)
        let rt = Runtime(state: (), viewport: Vec2(96, 64), pixelScale: 1) { _, _ in
            el().size(96, 64).child(el().absolute(x: 16, y: 8).size(32, 32)
                .bg(.black).dropShadow(x: 12, y: 5, blur: 9, color: .white))
        }
        let frame = rt.renderFrame(at: 0)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: frame.width, height: frame.height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        let target = try #require(device.makeTexture(descriptor: descriptor))
        try autoreleasepool {
            let dropped = try #require(renderer.commandQueue.makeCommandBuffer())
            try renderer.encodeUI(frame: frame, into: target, commandBuffer: dropped).get()
            #expect(dropped.status == .notEnqueued)
        }
        let abandoned = renderer.dropShadowStats()
        #expect(abandoned.cacheMisses == 1 && abandoned.cacheHits == 0)
        for _ in 0..<2 {
            let submitted = try #require(renderer.commandQueue.makeCommandBuffer())
            try renderer.encodeUI(frame: frame, into: target, commandBuffer: submitted).get()
            submitted.commit()
            submitted.waitUntilCompleted()
            #expect(submitted.status == .completed)
        }
        let final = renderer.dropShadowStats()
        #expect(final.cacheMisses == 2 && final.cacheHits == 1)
        #expect(final.blurPassesEncoded == 2 * abandoned.blurPassesEncoded)
    }
}
#endif

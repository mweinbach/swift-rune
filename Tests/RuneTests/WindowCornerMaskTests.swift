import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Client-side window corner mask")
struct WindowCornerMaskTests {
    @Test func usesBackingScaleIndependentOfContentZoom() {
        let rt = Runtime<Float>(state: 1.5, viewport: Vec2(800, 600), pixelScale: 2) { zoom, cx in
            cx.zoom(zoom)
            return el().sizeFull()
        }
        _ = rt.frame(at: 0)
        #expect(rt.pixelScale == 3)
        #expect(WindowCornerMask.deviceRadius(12, scale: rt.windowScale()) == 24)
        #expect(WindowCornerMask.deviceRadius(0, scale: rt.windowScale()) == 0)
        rt.update { zoom, _ in zoom = 0.75 }
        _ = rt.frame(at: 0.1)
        #expect(rt.pixelScale == 1.5)
        #expect(WindowCornerMask.deviceRadius(12, scale: rt.windowScale()) == 24)
        rt.setViewport(Vec2(800, 600), pixelScale: 1.5)
        _ = rt.frame(at: 0.2)
        #expect(WindowCornerMask.deviceRadius(12, scale: rt.windowScale()) == 18)
    }

    @Test func cpuMaskOnlyTouchesDamagedCornerSamplesAndPreservesPaddedBacking() {
        let original = CpuBootTarget(width: 40, height: 30, stride: 176,
                                     pixels: [UInt8](repeating: 255, count: 30 * 176))
        var target = original
        WindowCornerMask.apply(&target, radius: 6, rects: [[0, 24, 6, 30]])
        #expect(target.pixels[29 * 176] == 0)
        #expect(target.pixels[29 * 176 + 39 * 4] == 255)
        #expect(original.pixels[29 * 176] == 255)
        let crossing = Array(target.pixels[(28 * 176 + 4)..<(28 * 176 + 8)])
        #expect(crossing.allSatisfy { $0 > 0 && $0 < 255 && $0 == crossing[0] })
        for row in 0..<30 {
            let start = row * 176
            #expect(target.pixels[(start + 160)..<(start + 176)].allSatisfy { $0 == 255 })
        }
        target = original
        WindowCornerMask.apply(&target, radius: 0, rects: [])
        #expect(target.pixels == original.pixels)
        WindowCornerMask.apply(&target, radius: 6, rects: [])
        #expect(target.pixels[29 * 176 + 39 * 4] == 0)
        #expect(target.pixels[0] == 255)
        #expect(target.pixels[39 * 4] == 255)
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test(arguments: [false, true]) @MainActor
    func glDrawFadesBothBottomCornersAndNeverAccumulatesAcrossFrames(srgb: Bool) throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(40, 30), pixelScale: 1) { _, _ in
            el().sizeFull().bg(Color(r: 1, g: 0, b: 0))
        }
        rt.srgbBlend = srgb
        let frame = rt.renderFrame(at: 0)
        try withTestGLTarget { renderer, capture in
            func masked(_ radius: Float) throws -> Frame {
                try capture(40, 30) {
                    try renderer.draw(frame)
                    try renderer.maskBottomCorners(width: 40, height: 30, radius: radius, srgbBlend: srgb)
                }
            }
            let pixels = try masked(6)
            #expect(pixels.pixel(x: 0, y: 0).w == 255)
            #expect(pixels.pixel(x: 39, y: 0).w == 255)
            #expect(pixels.pixel(x: 0, y: 29).w == 0)
            #expect(pixels.pixel(x: 39, y: 29).w == 0)
            #expect(pixels.pixel(x: 6, y: 28).w == 255)
            #expect(pixels.pixel(x: 33, y: 28).w == 255)
            #expect(pixels.pixel(x: 0, y: 23).w == 255)
            #expect(pixels.pixel(x: 39, y: 23).w == 255)
            let across = pixels.pixel(x: 1, y: 28)
            #expect(across.w > 0 && across.w < 255)
            let a = Double(across.w) / 255
            let expected = srgb ? a : (a > 0.0031308 ? 1.055 * pow(a, 1 / 2.4) - 0.055 : 12.92 * a)
            #expect(abs(Double(across.x) - expected * 255) <= 2)
            let repeated = try masked(6)
            #expect(repeated.pixel(x: 1, y: 28) == across)
            let narrow = try masked(4)
            let wide = try masked(9)
            #expect(narrow.pixel(x: 0, y: 25).w == 255)
            #expect(wide.pixel(x: 0, y: 25).w == 0)
            let square = try masked(0)
            for y in 0..<30 {
                for x in 0..<40 {
                    #expect(square.pixel(x: x, y: y).w == 255)
                }
            }
        }
    }
    #endif
}

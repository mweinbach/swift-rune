import Testing
import RuneMotion
@testable import Rune

@Suite("Pixel placement, source coordinates and snapped aspect")
struct PicturePlacementPaintTests {
    private func image(width: Int, height: Int) -> Pixels {
        var bytes: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                bytes += [UInt8(truncatingIfNeeded: x * 23 + 17), UInt8(truncatingIfNeeded: y * 29 + 31), 211, 255]
            }
        }
        let px = Pixels()
        px.set(width: UInt32(width), height: UInt32(height), rgba: bytes)
        return px
    }

    private func emitted(_ frame: RenderFrame) throws -> SIMD4<Float> {
        try #require(frame.instances.first { $0.params.y == KIND_IMAGE }).rect
    }

    private func paintedBox(_ frame: RenderFrame) throws -> SIMD4<Float> {
        try #require(frame.instances.first { $0.params.y == KIND_RECT && $0.fill.w > 0 }).rect
    }

    @Test(arguments: [Float(1), 1.25, 1.5, 2])
    func placementMatchesEmittedGeometry(scale: Float) throws {
        let px = image(width: 15, height: 5)
        let box = SIMD2<Float>(20, 20)
        let places: [SurfacePlace] = [.centered, .anchored(.start, .end), .anchored(.end, .start), .centered.withUnscaled(true)]
        for fit in [SurfaceFit.fit, .fill] {
            for place in places {
                let rt = Runtime<Void>(state: (), viewport: Vec2(64, 64), pixelScale: scale) { _, _ in
                    el().size(64, 64).child(el().absolute(x: 8, y: 12).size(20, 20).pixelsFit(px, fit)
                        .surfaceAnchor(place.anchor.0, place.anchor.1).surfaceUnscaled(place.unscaled)
                        .imageFilter(.nearest))
                }
                let local = try emitted(rt.renderFrame(at: 0)) / scale - SIMD4<Float>(8, 12, 0, 0)
                let want = try #require(fit.placement(place, elementSize: box, imageSize: (15, 5), scale: scale))
                for i in 0...3 { #expect(abs(local[i] - want.rect[i]) < 0.0001) }
            }
        }
    }

    @Test func sourceCoordinatesSelectTheActualNearestTexel() throws {
        let cases: [(SurfacePlace, Int, Int, Int, Float)] = [
            (.centered, 9, 3, 10, 1), (.centered, 9, 3, 10, 2), (.anchored(.start, .end), 3, 9, 10, 1),
            (.centered.withUnscaled(true), 5, 3, 10, 1), (.centered.withUnscaled(true), 5, 3, 8, 2)
        ]
        for (place, w, h, side, scale) in cases {
            let px = image(width: w, height: h)
            let length = Float(side)
            let size = SIMD2<Float>(repeating: length)
            let rt = Runtime<Void>(state: (), viewport: Vec2(length, length), pixelScale: scale) { _, _ in
                el().size(length, length).bg(.black).pixelsFit(px, .fit)
                    .surfaceAnchor(place.anchor.0, place.anchor.1).surfaceUnscaled(place.unscaled)
                    .imageFilter(.nearest)
            }
            rt.setSrgbBlend(true)
            let frame = rt.renderFrame(at: 0)
            let n = Int(length * scale)
            var target = CpuBootTarget(width: n, height: n)
            _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &target, threads: 1)
            for y in 0..<n {
                for x in 0..<n {
                    let i = (y * n + x) * 4
                    let actual = SIMD4(target.pixels[i + 2], target.pixels[i + 1], target.pixels[i], target.pixels[i + 3])
                    let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5) / scale
                    let expected: SIMD4<UInt8>
                    if let src = SurfaceFit.fit.sourcePoint(p, place: place, elementSize: size,
                                                           imageSize: (UInt32(w), UInt32(h)), scale: scale) {
                        let u = min(w - 1, Int(src.x.rounded(.down)))
                        let v = min(h - 1, Int(src.y.rounded(.down)))
                        expected = SIMD4(UInt8(truncatingIfNeeded: u * 23 + 17), UInt8(truncatingIfNeeded: v * 29 + 31), 211, 255)
                    } else {
                        expected = SIMD4(0, 0, 0, 255)
                    }
                    #expect(actual == expected, "at \(p) with \(w) by \(h) texels, scale \(scale)")
                }
            }
        }
    }

    @Test func snappedPinFillsAnExactAspectBox() throws {
        let px = image(width: 16, height: 9)
        let rt = Runtime<Void>(state: (), viewport: Vec2(800, 600), pixelScale: 1) { _, _ in
            el().size(800, 600).child(
                el().absolute(x: 8, y: 117.6).size(590, 331.875).bg(.black)
                    .child(el().pin(top: 0, right: 0, bottom: 0, left: 0).pixelsFit(px, .fit)))
        }
        let frame = rt.renderFrame(at: 0)
        let box = try paintedBox(frame)
        #expect(box == SIMD4(8, 118, 590, 331))
        #expect(try emitted(frame) == box)
    }

    private func board(_ px: Pixels, _ rect: Live<MotionRect>, _ scale: Float) -> Runtime<Void> {
        Runtime(state: (), viewport: Vec2(1_200, 900), pixelScale: scale) { _, _ in
            let tile: El<Void> = el().absolute(x: 0, y: 0).size(100, 100).liveRect(rect.binding)
            return el().size(1_200, 900)
                .child(tile.key("bg").bg(.black))
                .child(tile.key("img").pixelsFit(px, .fit))
        }
    }

    @Test(arguments: [Float(1), 1.25, 1.5, 1.75, 2])
    func exactAspectNeverLeavesSideSliversDuringLivePanAndZoom(scale: Float) throws {
        for (width, height) in [(16, 9), (31, 13)] {
            let px = image(width: width, height: height)
            let rect = Live(MotionRect.fromXYWH(8, 117.6, 590, 590 * Float(height) / Float(width)))
            let rt = board(px, rect, scale)
            for (i, w) in [Float(17), 55.5, 101.3, 199.7, 333, 590, 591].enumerated() {
                let h = w * Float(height) / Float(width)
                for step in 0..<8 {
                    let x = 7 + Float(step) * 0.13 + Float(i) * 0.07
                    let y = 11 + Float((step * 3 + 1) % 8) * 0.13
                    rect.set(.fromXYWH(x, y, w, h))
                    let frame = rt.renderFrame(at: Double(i * 8 + step) / 60)
                    let box = try paintedBox(frame)
                    #expect(try emitted(frame) == box, "pan \(x), \(y) zoom \(w) by \(h)")
                }
            }
        }
    }

    @Test func horizontalPanPreservesLetterboxHeight() throws {
        let px = image(width: 16, height: 9)
        let rect = Live(MotionRect.fromXYWH(10, 20, 589.4, 442.05))
        let rt = board(px, rect, 1)
        var widths = Set<Float>()
        for i in 0..<10 {
            rect.set(.fromXYWH(10 + Float(i) * 0.1, 20, 589.4, 442.05))
            let frame = rt.renderFrame(at: Double(i) / 60)
            let box = try paintedBox(frame), image = try emitted(frame)
            widths.insert(box.z)
            #expect(image.x == box.x && image.z == box.z)
            #expect(image.w == 332)
        }
        #expect(widths == [589, 590])
    }
}

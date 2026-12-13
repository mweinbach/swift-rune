import Foundation
import Testing
@testable import Rune

@Suite("Closed strokes under an anchor drag")
@MainActor
struct StrokeSeamTests {
    @Test func translucentMiterHasNeitherSeamNorDoubleBlend() throws {
        let style = StrokeStyle(cap: .butt, join: .miter)
        let color = Color.white.alpha(0.65)
        let painter = CpuPainter(threads: 1)
        func render(_ points: [Vec2], closed: Bool, width: Int, height: Int) throws -> [UInt8] {
            let shape = Shape().strokeStyled(points, closed: closed, width: 6, style: style, color: color)
            let size = Vec2(Float(width), Float(height))
            let runtime = Runtime(state: shape, viewport: size, pixelScale: 1) { shape, _ in
                el().size(size.x, size.y).fill(.black).shape(shape)
            }
            let frame = runtime.renderFrame(at: 0)
            if closed {
                #expect(!frame.instances.contains { $0.params.y == KIND_SEGMENT })
                #expect(frame.instances.contains { $0.params.y == KIND_TRIANGLE })
            }
            var target = CpuBootTarget(width: frame.width, height: frame.height)
            _ = try painter.paint(CpuBootScene(frame: frame), into: &target)
            return target.pixels
        }
        let straight = try render([Vec2(10, 24), Vec2(70, 24)], closed: false, width: 80, height: 48)
        let reference = straight[(24 * 80 + 40) * 4 + 2]
        #expect(reference > 100 && reference < 230)

        var ring = [Vec2]()
        for i in 0..<1024 {
            let a = Float.pi * 2 * Float(i) / 1024
            ring.append(Vec2(110 + 80 * cosf(a), 110 + 80 * sinf(a)))
        }
        ring[0].x += 24
        let pixels = try render(ring, closed: true, width: 240, height: 220)
        let peak = stride(from: 2, to: pixels.count, by: 4).lazy.map { pixels[$0] }.max() ?? 0
        #expect(peak <= reference)
        for (x, y) in [(196, 110), (30, 110), (110, 30), (110, 190)] {
            #expect(pixels[(y * 240 + x) * 4 + 2] == reference)
        }
        #expect(pixels[(110 * 240 + 110) * 4 + 2] == 0)
    }
}

import Foundation
import Testing
@testable import Rune

@Suite("Prepared CPU vector scanlines")
struct CpuPreparedShapeTests {
    private typealias Point = SIMD2<Float>
    private typealias Quad = SIMD4<Float>
    private let width = 140
    private let height = 80
    private let clear: Quad = [0.08, 0.1, 0.14, 1]

    private func segment(_ a: Point, _ b: Point, _ half: Float, _ round: Bool,
                         color: Quad = [0.4, 0.2, 0.3, 0.65], clip: Quad = NO_CLIP) -> RenderInstance {
        let margin = max(half, 0.5) + 1
        let bounds = Quad(min(a.x, b.x) - margin, min(a.y, b.y) - margin,
                          abs(a.x - b.x) + 2 * margin, abs(a.y - b.y) + 2 * margin)
        return RenderInstance(rect: bounds, radii: [a.x, a.y, b.x, b.y], fill: color,
                              params: [half, KIND_SEGMENT, round ? 1 : 0, 1], clip: clip)
    }

    private func triangle(_ a: Point, _ b: Point, _ c: Point, _ mask: UInt32,
                          color: Quad = [0.2, 0.3, 0.55, 0.65], clip: Quad = NO_CLIP) -> RenderInstance {
        let x = min(a.x, b.x, c.x) - 1, y = min(a.y, b.y, c.y) - 1
        let bounds = Quad(x, y, max(a.x, b.x, c.x) + 1 - x, max(a.y, b.y, c.y) + 1 - y)
        return RenderInstance(rect: bounds, radii: [a.x, a.y, b.x, b.y], fill: color,
                              params: [Float(mask), KIND_TRIANGLE, 0, 1], uv: [c.x, c.y, 0, 0], clip: clip)
    }

    /// No row narrowing, span fill or occlusion. Every covered sample uses
    /// the scalar box shader and ordinary UNORM blending in draw order.
    private func scalar(_ values: [RenderInstance]) throws -> [UInt8] {
        var target = CpuBootTarget(width: width, height: height)
        _ = try CpuBoot.paint(.init(instances: [], size: (width, height), clear: clear), into: &target)
        target.pixels.withUnsafeMutableBufferPointer { storage in
            for i in values {
                let clip = CpuBootShade.Clip.of(i)
                let r = CpuBootBin.pixelBounds(i, width: Int32(width), height: Int32(height))
                guard r.z > r.x && r.w > r.y else { continue }
                for y in Int(r.y)..<Int(r.w) {
                    for x in Int(r.x)..<Int(r.z) {
                        let p = Point(Float(x) + 0.5, Float(y) + 0.5)
                        let c = CpuBootShade.boxes(i, kind: UInt32(i.params.y), p: p) * clip.alpha(p)
                        if c != .zero {
                            CpuBootBlend.overRGBA(storage.baseAddress!, at: (y * width + x) * 4, c: c)
                        }
                    }
                }
            }
        }
        return target.pixels
    }

    private func verify(_ instances: [RenderInstance], sourceLocation: SourceLocation = #_sourceLocation) throws {
        let expected = try scalar(instances), blank = try scalar([])
        let scene = CpuBootScene(instances: instances, size: (width, height), clear: clear)
        let draws = expected != blank
        #expect(draws, sourceLocation: sourceLocation)
        for workers in [1, 4] {
            var target = CpuBootTarget(width: width, height: height)
            let report: CpuBootReport
            if workers == 1 {
                report = try CpuBoot.paint(scene, into: &target, threads: 1)
            } else {
                report = try CpuPainter(threads: workers).paint(scene, into: &target).report
            }
            let first = expected.indices.first { expected[$0] != target.pixels[$0] }
            #expect(first == nil, sourceLocation: sourceLocation)
            #expect(report.spanPx > 0, sourceLocation: sourceLocation)
        }
    }

    @Test("Segment spans match scalar antialiasing in both directions at extreme zoom and with clips")
    func segments() throws {
        var rounded = segment([10, 10], [130, 70], 4, true, clip: [30, 15, 110, 65])
        rounded.roundClipCorners([8, 4, 10, 6])
        var soft = segment([10, 60], [130, 60], 2, false, clip: [25, 40, 115, 75])
        soft.fade.x = 0x44004600
        let lines = [
            segment([4, 8], [130, 8], 0.25, false), segment([130, 14.3], [4, 14.3], 0.5, true),
            segment([10, 22], [120, 22], 3.5, false),
            segment([120, 32], [10, 32], 4.2, true, clip: [20, 25, 105, 45]),
            segment([18.5, 2], [18.5, 76], 0.5, false), segment([28, 75], [28, 5], 2.75, true),
            segment([2, 2], [136, 78], 0.5, true), segment([135, 3], [5, 77], 0.3, false),
            segment([8, 68], [128, 12], 5, true), segment([45, 4], [61, 76], 3.2, false),
            segment([70, 40], [70, 40], 4.5, true), segment([85, 40], [85, 40], 4.5, false),
            segment([95, 40], [95, 40], 0.3, true), segment([10, 50], [100, 50], 0, true),
            rounded, soft, segment([-500_000, -250_000], [500_140, 250_080], 2.5, true),
            segment([-1_000_000, 42.25], [1_000_000, 42.25], 1.25, false)
        ]
        try verify(lines)
    }

    @Test("All AA masks, both windings, edge ownership, slivers and degenerate triangles are byte exact")
    func triangles() throws {
        var values: [RenderInstance] = []
        for aa: UInt32 in 0...7 {
            let x = Float(aa % 4) * 33 + 4, y = Float(aa / 4) * 38 + 3
            let a = Point(x, y + 2), b = Point(x + 28, y + 9), c = Point(x + 7, y + 31)
            values.append(aa.isMultiple(of: 2) ? triangle(a, b, c, aa) : triangle(a, c, b, aa))
        }
        let a: Point = [40.2, 18.7], b: Point = [98.6, 12.3], c: Point = [104.1, 66.8], d: Point = [35.4, 61.2]
        values += [triangle(a, b, c, 3), triangle(c, d, a, 3)]
        var clipped = triangle([10, 10], [134, 15], [55, 77], 7, clip: [32, 16, 108, 64])
        clipped.roundClipCorners([6, 6, 6, 6])
        values += [
            triangle([2, 74], [136, 6], [137, 8], 7),
            triangle([20, 20], [40, 40], [60, 60], 7),
            triangle([10, 10], [10, 10], [50, 50], 0),
            triangle([10, 10], [10, 10], [50, 50], 7),
            triangle([-500_000, -100_000], [500_140, 100_080], [88, 72], 5), clipped
        ]
        try verify(values)
    }

    @Test("Partial opaque occluders split visible ranges without painting through the clip")
    func occlusion() throws {
        var values: [RenderInstance] = [
            segment([2, 8], [138, 72], 9, true),
            triangle([4, 66], [132, 66], [50, 1], 7),
            segment([2, 32], [135, 32], 3, false)
        ]
        for i in 0..<14 {
            let x = Float(i * 9 + 4)
            values.append(RenderInstance(rect: [x, 22, 4, 36], fill: [0.25, 0.45, 0.82, 1],
                                         params: [0, KIND_RECT, 0, 1], clip: [6, 24, 130, 55]))
        }
        try verify(values)
    }
}

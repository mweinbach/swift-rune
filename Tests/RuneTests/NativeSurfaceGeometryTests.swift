import Foundation
import Testing
@testable import Rune

#if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
import CoreVideo
import IOSurface
import Metal
#endif

@Suite("Surface orientation, presentation and color metadata")
struct NativeSurfaceGeometryTests {
    private let orientations: [Orient] = [
        .up, .rotate90CW, .rotate180, .rotate270CW, .flipH, .flipV, .transpose, .transverse
    ]

    @Test func dihedralGroup() {
        var valid = Set<Orient>()
        for a in -2...2 {
            for b in -2...2 {
                for c in -2...2 {
                    for d in -2...2 {
                        let orient = Orient(m00: Float(a), m01: Float(b), m10: Float(c), m11: Float(d))
                        if orient.isValid { valid.insert(orient) }
                    }
                }
            }
        }
        #expect(valid == Set(orientations))
        #expect(valid.count == 8)
        for o in orientations {
            let transform = Orient.fromMatrix(a: Double(o.m00), b: Double(o.m01), c: Double(o.m10), d: Double(o.m11))
            #expect(transform == o)
            #expect(o.then(o.inverse) == .up)
        }
        #expect(Orient.fromMatrix(a: -0.0005, b: 1, c: -1, d: 0.0005) == .rotate90CW)
        #expect(Orient.fromMatrix(a: 1, b: 1, c: 0, d: 1) == .up)
        #expect(Orient.fromMatrix(a: .nan, b: 1, c: -1, d: .infinity) == .up)
    }

    @Test func cornersAndDisplaySize() throws {
        let surface = NativeSurface()
        let pixels = try ByteFrame(width: 6, height: 4, format: .bgra, color: .srgb,
                                   planes: [Data(repeating: 127, count: 6 * 4 * 4)])
        let corners: [(SIMD2<Float>, SIMD2<Float>)] = [
            ([0, 0], [5, 0]), ([3, 0], [3, 5]), ([5, 3], [0, 3]), ([0, 5], [0, 0]),
            ([5, 0], [0, 0]), ([0, 3], [5, 3]), ([0, 0], [0, 5]), ([3, 5], [3, 0])
        ]
        for (index, o) in orientations.enumerated() {
            let before = surface.revision
            try surface.pushBytesOriented(pixels, orient: o, frameId: UInt64(index))
            let frame = try #require(surface.currentFrame())
            #expect(surface.revision > before)
            #expect(frame.size == (6, 4))
            #expect(frame.orient == o)
            let swapped = [1, 3, 6, 7].contains(index)
            let (w, h) = frame.displaySize
            #expect(w == (swapped ? 4 : 6))
            #expect(h == (swapped ? 6 : 4))
            func mapped(_ p: SIMD2<Float>) -> SIMD2<Float> {
                let center = SIMD2<Float>(Float(w), Float(h)) * 0.5
                let v = p + SIMD2(repeating: 0.5) - center
                return SIMD2(o.m00 * v.x + o.m01 * v.y + 2.5, o.m10 * v.x + o.m11 * v.y + 1.5)
            }
            #expect(mapped(corners[index].0) == .zero)
            #expect(mapped(corners[index].1) == SIMD2(5, 0))
            let fit = SurfaceDraw(surface: surface, rect: [0, 0, 12, 12])
            let fitRect: SIMD4<Float> = swapped ? [2, 0, 8, 12] : [0, 2, 12, 8]
            #expect(fit.imageGeometry(frame: frame).rect == fitRect)
        }
        let revision = surface.revision
        for o in [Orient(m00: 1, m01: 1, m10: 0, m11: 1), Orient(m00: 0, m01: 0, m10: 0, m11: 0),
                  Orient(m00: 1, m01: .nan, m10: 0, m11: 1)] {
            #expect(throws: FrameError.invalidOrient) {
                try surface.pushBytesOriented(pixels, orient: o, frameId: 90)
            }
            #expect(surface.revision == revision)
            #expect(surface.currentFrame()?.id == 7)
        }
    }

    @Test func placementAndFilterAreLocalToDraw() throws {
        let surface = NativeSurface()
        try surface.pushBytes(.synthetic(width: 6, height: 4, index: 1), frameId: 1)
        let frame = try #require(surface.currentFrame())
        let first = SurfaceDraw(surface: surface, fit: .fit, beforeInstance: 3, rect: [2, 0, 12, 12])
        var second = first.withPlace(SurfacePlace(anchor: (.end, .start))).withImageFilter(.nearest)
        second.fit = .fill
        second.opacity = 0.75
        second.clip = [3, 1, 14, 8]
        let lhs = first.glUniforms(frame: frame, mirrored: false, srgbBlend: false, width: 24, height: 12)
        let rhs = second.glUniforms(frame: frame, mirrored: false, srgbBlend: false, width: 24, height: 12)
        #expect(first.surface.key == second.surface.key)
        #expect(lhs[2] == SIMD4(2, 2, 12, 8))
        #expect(rhs[2] == SIMD4(-4, 0, 18, 12))
        #expect(lhs[4] == first.clip)
        #expect(rhs[4] == second.clip)
        #expect(lhs[7].w == 1)
        #expect(rhs[7].w == 0.75)
        #expect(lhs[8].y == 6)
        #expect(rhs[8].y == 0)
        let unscaled = SurfacePlace(anchor: (.start, .end), unscaled: true)
        let bounds = unscaled.imageRect(forNode: [0.3, 1.7, 3, 7], imageSize: (6, 4), fit: .fill)
        #expect(bounds == SIMD4(0, 5, 6, 4))
    }

    @Test func revisionsAndDrawStamps() throws {
        let surface = NativeSurface(id: 9)
        let initial = surface.revision
        #expect(initial != NativeSurface(id: 9).revision)
        #expect(initial == surface.filtered(.nearest).revision)
        surface.clear()
        surface.setMirrored(false)
        #expect(surface.revision == initial)
        let bytes = ByteFrame.synthetic(width: 16, height: 16, index: 0)
        try surface.pushBytes(bytes, frameId: 3)
        let pushed = surface.revision
        #expect(pushed > initial)
        surface.setMirrored(true)
        let mirrored = surface.revision
        #expect(mirrored > pushed)
        surface.setMirrored(true)
        #expect(mirrored == surface.revision)
        surface.clear()
        let cleared = surface.revision
        #expect(cleared > mirrored)
        surface.clear()
        #expect(surface.revision == cleared)
        try surface.pushBytes(bytes, frameId: 3)
        #expect(surface.revision > cleared)
        let draw = SurfaceDraw(surface: surface, beforeInstance: 3, rect: [0, 0, 100, 50])
        let stamp = draw.stamp()
        #expect(stamp == draw.stamp())
        var variant = draw
        variant.rect.x = -0.0
        #expect(stamp != variant.stamp())
        #expect(stamp != draw.withImageFilter(.nearest).stamp())
        #expect(stamp != draw.withPlace(SurfacePlace(anchor: (.start, .end))).stamp())
        variant = draw
        variant.fadeOrigin.x = .nan
        #expect(stamp != variant.stamp())
        #expect(variant.stamp() == variant.stamp())
        try surface.pushBytes(bytes, frameId: 3)
        #expect(draw.stamp() != stamp)
    }

    @Test func extendedTransferAndGamut() {
        for x in (0...255).map({ Float($0) / 255 }) + [-0.5, -0.0, 0.04044, 0.04045, 0.04046, 1.5] {
            let expected: Float = x <= 0.04045 ? x / 12.92 : powf((x + 0.055) / 1.055, 2.4)
            #expect(ByteFrame.transferToLinear(x, .srgb).bitPattern == expected.bitPattern)
        }
        let color = SurfaceColorInfo(matrix: .bt709, transfer: .srgb, gamut: .displayP3)
        let red = ByteFrame.nv12Reference(y: 54, cb: 99, cr: 255, format: .nv12Full, color: .srgb)
        let p3Red = ByteFrame.nv12Reference(y: 54, cb: 99, cr: 255, format: .nv12Full, color: color)
        #expect(p3Red == color.gamut.linearToSRGB(red))
        #expect(p3Red.x > 1.2)
        #expect(p3Red.y < -0.04)
    }

    #if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
    @Test func pixelBufferColorsAndLayouts() throws {
        let surface = NativeSurface()
        for format in [SurfacePixelFormat.rgba16Float, .p010Video, .p010Full, .nv12Video] {
            let planes = try format.planeByteSizes(width: 16, height: 8).map { Data(count: $0) }
            let color = SurfaceColorInfo(matrix: .bt2020, transfer: format.isP010 ? .pq : .linear, gamut: .bt2020)
            let bytes = try ByteFrame(width: 16, height: 8, format: format, color: color, planes: planes)
            let original = try CoreVideoPixelBuffer.fromBytes(bytes)
            #expect(try original.surfaceFormat() == format)
            #expect(try original.validatedColorInfo() == color)
            let override = original.withColor(.srgb)
            #expect(try override.validatedColorInfo() == .srgb)
            #expect(try original.validatedColorInfo() == color)
            CVBufferSetAttachment(original.cvBuffer, kCVImageBufferContentLightLevelInfoKey,
                                  Data([3, 232, 0, 0]) as CFData, .shouldPropagate)
            #expect(original.hdrPeakNits == 1_000)
            try surface.pushOriented(original.withHDRPeakNits(2_000), orient: .rotate90CW, frameId: 1)
            #expect(surface.currentFrame()?.format == format)
            #expect(surface.currentFrame()?.hdrPeakNits == (format.isP010 ? 2_000 : nil))
            CVBufferSetAttachment(original.cvBuffer, kCVImageBufferColorPrimariesKey, "invalid" as CFString, .shouldPropagate)
            #expect(throws: NativeSurfaceError.self) { try surface.push(original, frameId: 2) }
            #expect(surface.currentFrame()?.id == 1)
            try surface.push(override, frameId: 3)
            #expect(surface.currentFrame()?.color == .srgb)
            CVBufferRemoveAttachment(original.cvBuffer, kCVImageBufferColorPrimariesKey)
            CVBufferRemoveAttachment(original.cvBuffer, kCVImageBufferTransferFunctionKey)
            let expected: SurfaceTransfer = format == .rgba16Float ? .linear : .bt709
            #expect(try original.validatedColorInfo().transfer == expected)
        }
    }
    #endif
}

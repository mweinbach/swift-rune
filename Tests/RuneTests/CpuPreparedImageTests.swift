import RuneRef
import Testing
@testable import Rune

@Suite("CPU image spans and prepared sampling")
struct CpuPreparedImageTests {
    private func pattern(_ width: Int, _ height: Int, opaque: Bool) -> [UInt8] {
        var bytes: [UInt8] = []
        for n in 0..<(width * height) {
            let a = n % 9 == 5 ? UInt8(truncatingIfNeeded: n * 13) : 255
            bytes.append(UInt8(truncatingIfNeeded: n))
            bytes.append(UInt8(truncatingIfNeeded: n * 19))
            bytes.append(UInt8(truncatingIfNeeded: 255 - n))
            bytes.append(opaque ? 255 : a)
        }
        return bytes
    }

    private func quad(_ rect: SIMD4<Float>, flags: UInt32 = 0) -> RenderInstance {
        RenderInstance(rect: rect, fill: SIMD4(repeating: 1), params: [0, KIND_IMAGE, Float(flags), 0],
                       uv: [0, 0, rect.z, rect.w])
    }

    private func check(_ instance: RenderInstance, width: Int, height: Int,
                       image: CpuBootImage, srgb: Bool = true) throws -> CpuBootReport {
        let atlas = RGBA8Atlas(width: image.width, height: image.height, texels: image.data)
        var frame = RenderFrame(width: width, height: height, srgbBlend: srgb, images: atlas)
        frame.clearColor = .zero
        frame.instances = [instance]
        let scene = CpuBootScene(frame: frame)
        var target = CpuBootTarget(width: width, height: height)
        let report = try CpuBoot.paint(scene, into: &target, threads: 1)
        var expected = [UInt8](repeating: 0, count: target.pixels.count)
        let clip = CpuBootShade.Clip.ofStops(instance, scene.fadeStops)
        expected.withUnsafeMutableBufferPointer { bytes in
            for y in 0..<height {
                for x in 0..<width {
                    let point = SIMD2<Float>(Float(x) + 0.5, Float(y) + 0.5)
                    let value = CpuBootShade.image(instance, page: image, p: point, srgbBlend: srgb)
                    let color = value * clip.alpha(point)
                    if color == .zero { continue }
                    let offset = y * target.stride + x * 4
                    if srgb { CpuBootBlend.overRGBA(bytes.baseAddress!, at: offset, c: color) }
                    else { CpuBootBlend.overRGBALinear(bytes.baseAddress!, at: offset, c: color) }
                }
            }
        }
        if let offset = expected.indices.first(where: { expected[$0] != target.pixels[$0] }) {
            Issue.record("Mismatch at byte \(offset) expected \(expected[offset]), got \(target.pixels[offset]), flags \(instance.params), rect \(instance.rect), srgb \(srgb)")
        }
        return report
    }

    @Test func opaqueRowsCoverEveryByteAndDoNotShade() throws {
        let image = CpuBootImage(width: 257, height: 3, data: pattern(257, 3, opaque: true))
        let result = try check(quad([0, 0, 257, 3]), width: 257, height: 3, image: image)
        #expect(result.spanPx == 771)
        #expect(result.shadedPx == 0)
    }

    @Test func clippedRoundedOpaqueRowsSplitFromEdges() throws {
        let image = CpuBootImage(width: 75, height: 39, data: pattern(75, 39, opaque: true))
        for radii: SIMD4<Float> in [[12, 8, 0, 18], [-12, 6, -3, 0]] {
            var i = quad([-1, 2, 75, 39])
            i.radii = radii
            i.clip = [1.25, 3.125, 71.75, 39.25]
            let report = try check(i, width: 73, height: 43, image: image)
            #expect(report.spanPx > 600)
            #expect(report.shadedPx > 0)
        }
    }

    @Test func mixedAlphaFilteredCropsAndWideColorPreserveScalarPixels() throws {
        let image = CpuBootImage(width: 21, height: 9, data: pattern(21, 9, opaque: false))
        for flags: UInt32 in [0, IMAGE_FLAG_PREMULTIPLIED, IMAGE_FLAG_LINEAR | IMAGE_FLAG_BT2020,
                              IMAGE_FLAG_DISPLAY_P3, IMAGE_FLAG_INVERT, IMAGE_FLAG_TINT | IMAGE_FLAG_PREMULTIPLIED] {
            let i = quad([1, 1, 21, 9], flags: flags)
            let report = try check(i, width: 23, height: 10, image: image)
            if flags == 0 || flags == IMAGE_FLAG_PREMULTIPLIED {
                #expect(report.spanPx > 0 && report.shadedPx > 0)
            }
            var scaled = i
            scaled.rect = [-0.35, 1.25, 28.75, 12.25]
            scaled.uv = [4.3, 1.75, 0.45, 6.125]
            scaled.border = [4, 1, 12, 9]
            scaled.fill = [0.2, 0.3, 0.5, 0.65]
            for srgb in [true, false] {
                _ = try check(scaled, width: 29, height: 15, image: image, srgb: srgb)
            }
        }
    }

    @Test func extendRepeatAndMirrorUseTheImageRectForCoverage() throws {
        let image = CpuBootImage(width: 9, height: 6, data: pattern(9, 6, opaque: false))
        for wrap: Float in [2, 3, 4] {
            for flags: UInt32 in [0, IMAGE_FLAG_NEAREST, IMAGE_FLAG_TINT] {
                var i = quad([2.375, 1.25, 22.5, 17.75], flags: flags)
                i.uv = [1, 1, 7, 4]
                i.border = [-2.125, 2.5, 5.25, 3]
                i.params.w = wrap
                i.radii = [-3, 1.75, 3, 0.5]
                i.fill = [0.2, 0.3, 0.4, 0.55]
                _ = try check(i, width: 27, height: 21, image: image)
                i.border.x = -1_200_000
                i.border.y = 1_800_000
                _ = try check(i, width: 27, height: 21, image: image)
            }
        }
    }

    @Test func shortOrInvalidInputsCannotEnterTheDirectPath() throws {
        let short = CpuBootImage(width: 10, height: 10, data: pattern(10, 9, opaque: true))
        var i = quad([1, 1, 10, 10])
        let p = try #require(CpuBootPreparedImage(i, page: short, srgbBlend: true))
        #expect(p.directOffset == nil)
        #expect(p.texel(0, 9) == .zero)
        i.params.w = 4
        i.border = [0, 0, .infinity, 1]
        #expect(CpuBootPreparedImage(i, page: short, srgbBlend: true) == nil)
        i.params.w = 0
        i.uv.x = .nan
        #expect(CpuBootPreparedImage(i, page: short, srgbBlend: true) == nil)
    }
}

import RuneRef
import Testing
@testable import Rune

@Suite("Native image primitives and reference texture sampling", .serialized)
struct ReferenceImageSamplerTests {
    private func scene(wrap: UInt32, flags: UInt32, srgb: Bool, alpha: UInt8 = 255,
                       tint: SIMD4<Float> = SIMD4(repeating: 1)) -> RefScene {
        // Green guard texels expose any neighboring atlas-slot reads.
        let atlas = RGBA8Atlas(width: 4, height: 1, texels: [
            0,255,0,255, 255,0,0,alpha, 0,0,255,alpha, 0,255,0,255
        ])
        let rect = SIMD4<Float>(0, 0, 12, 1)
        let image = Primitive.image(
            rect: rect, uv: SIMD4(0.25, 0, 0.75, 1), tint: tint, clip: rect,
            sourceTexelBounds: wrap >= 2 ? SIMD4(3, 0, 4, 1) : .zero,
            flags: flags, wrap: Float(wrap)
        )
        return RefScene(width: 12, height: 1, srgbBlend: srgb, images: atlas, primitives: [image])
    }

    @Test(arguments: [false, true])
    func nearestNeverReadsNeighboringSlots(_ srgb: Bool) throws {
        for (mode, indices) in [
            (IMAGE_WRAP_EXTEND, [0,0,0,0,0,1,1,1,1,1,1,1]),
            (IMAGE_WRAP_REPEAT, [0,1,1,0,0,1,1,0,0,1,1,0]),
            (IMAGE_WRAP_MIRROR, [1,0,0,0,0,1,1,1,1,0,0,0])
        ] {
            let s = scene(wrap: mode, flags: IMAGE_FLAG_NEAREST, srgb: srgb)
            let frame = try RuneRef.render(s)
            for (x, i) in indices.enumerated() {
                let expected: SIMD4<UInt8> = i == 0 ? SIMD4(255,0,0,255) : SIMD4(0,0,255,255)
                #expect(frame.pixel(x: x, y: 0) == expected)
            }
            let filtered = try RuneRef.render(scene(wrap: mode, flags: 0, srgb: srgb))
            #expect((0..<12).allSatisfy { filtered.pixel(x: $0, y: 0).y == 0 })
        }
    }

    @Test func alphaTintIsAMask() throws {
        let s = scene(wrap: IMAGE_WRAP_MIRROR, flags: IMAGE_FLAG_TINT, srgb: true,
                      alpha: 128, tint: SIMD4(0, 1, 0, 1))
        let frame = try RuneRef.render(s)
        for x in 0..<12 {
            #expect(frame.pixel(x: x, y: 0) == SIMD4(0,128,0,255))
        }
    }

    @Test func nativeGPUAndReferenceAgree() throws {
        let renderer: OffscreenGPURenderer
        do { renderer = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        for srgb in [false, true] {
            for mode: UInt32 in [0, IMAGE_WRAP_EXTEND, IMAGE_WRAP_REPEAT, IMAGE_WRAP_MIRROR] {
                for flags: UInt32 in [IMAGE_FLAG_NEAREST, 0, IMAGE_FLAG_TINT | IMAGE_FLAG_NEAREST] {
                    let s = scene(wrap: mode, flags: flags, srgb: srgb,
                                  alpha: 128, tint: flags & IMAGE_FLAG_TINT != 0 ? SIMD4(0, 1, 0, 1) : SIMD4(repeating: 1))
                    let cpu = try RuneRef.render(s)
                    let gpu = try renderer.renderOffscreen(s)
                    let diff = RuneRef.compare(scene: s, expected: cpu, actual: gpu,
                                               channelTolerance: 2, maxFailingPixels: 0)
                    #expect(diff.passed, "sRGB \(srgb) wrap \(mode) flags \(flags), \(diff)")
                }
            }
        }
    }
}

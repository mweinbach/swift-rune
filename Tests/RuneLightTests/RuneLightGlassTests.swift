import Foundation
import Testing
@testable import RuneLight
#if canImport(Metal)
@preconcurrency import Metal
#endif
#if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
import CRuneGL
import CRuneOffscreenGL
import Rune
#endif

/// `glassShader` / `glass.frag`'s one-ray fast path for glass without dispersion (`abs(disp) < 1e-5`)
/// matches its eight-wavelength spectral path. Mirrors upstream `crates/rune-light/tests/render/glass.rs`.
@Suite("RuneLight Glass Dispersion Fast-Path Tests")
struct RuneLightGlassTests {
    private static let width = 96
    private static let height = 80

    private static func checkerPixels() -> [UInt8] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                if ((x / 8) + (y / 8)) % 2 == 0 {
                    bytes.append(contentsOf: [255, 64, 0, 255])
                } else {
                    bytes.append(contentsOf: [0, 128, 255, 255])
                }
            }
        }
        return bytes
    }

    private static func maxDiff(_ a: [UInt8], _ b: [UInt8]) -> Int {
        var worst = 0
        for (x, y) in zip(a, b) {
            worst = max(worst, abs(Int(x) - Int(y)))
        }
        return worst
    }

    #if canImport(Metal)
    private func makeRGBA8Texture(device: MTLDevice, bytes: [UInt8]) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: Self.width,
            height: Self.height,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        let tex = try #require(device.makeTexture(descriptor: desc))
        bytes.withUnsafeBytes { raw in
            tex.replace(
                region: MTLRegionMake2D(0, 0, Self.width, Self.height),
                mipmapLevel: 0,
                withBytes: raw.baseAddress!,
                bytesPerRow: Self.width * 4
            )
        }
        return tex
    }

    private func readRGBA8(from tex: MTLTexture) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: Self.width * Self.height * 4)
        out.withUnsafeMutableBytes { raw in
            tex.getBytes(
                raw.baseAddress!,
                bytesPerRow: Self.width * 4,
                from: MTLRegionMake2D(0, 0, Self.width, Self.height),
                mipmapLevel: 0
            )
        }
        return out
    }

    @Test("Metal glass without dispersion matches the eight-wavelength spectral path")
    func glassWithoutDispersionMatchesTheSpectralPath() throws {
        guard let (device, queue) = RuneLightTestSupport.requireMetalDevice() else { return }
        let zeros = [UInt8](repeating: 0, count: Self.width * Self.height * 4)
        var blackOpaque = zeros
        for i in stride(from: 3, to: blackOpaque.count, by: 4) { blackOpaque[i] = 255 }

        let backdrop = try makeRGBA8Texture(device: device, bytes: Self.checkerPixels())
        let fluence = try makeRGBA8Texture(device: device, bytes: blackOpaque)
        let out = try makeRGBA8Texture(device: device, bytes: blackOpaque)
        let glass = try GlassRenderer(
            device: device,
            width: UInt32(Self.width),
            height: UInt32(Self.height),
            pixelFormat: .rgba8Unorm
        )

        func render(dispersion: Float) throws -> [UInt8] {
            let slab = Glass.rounded(16.0, 12.0, 64.0, 56.0, radius: 14.0)
                .thickness(24.0)
                .bevel(12.0)
                .dispersion(dispersion)
            let cmd = try #require(queue.makeCommandBuffer())
            try glass.render(
                commandBuffer: cmd,
                glass: [slab],
                lights: [],
                settings: GlassSettings(),
                backdrop: backdrop,
                fluence: fluence,
                target: out
            )
            cmd.commit()
            cmd.waitUntilCompleted()
            #expect(cmd.status == .completed)
            return readRGBA8(from: out)
        }

        let oneRay = try render(dispersion: 0.0)
        // Just past the cutoff: eight wavelengths, all but on the same path.
        let spectral = try render(dispersion: 2e-5)
        let fringed = try render(dispersion: 0.03)

        #expect(
            Self.maxDiff(oneRay, fringed) > 8,
            "the scene doesn't show dispersion, so it can't tell the paths apart"
        )
        let diff = Self.maxDiff(oneRay, spectral)
        #expect(diff <= 2, "glass without dispersion drifted from the spectral path by \(diff)/255")
    }
    #endif

    #if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
    @Test("GL glass without dispersion matches the eight-wavelength spectral path")
    func glGlassWithoutDispersionMatchesTheSpectralPath() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let glass = try GlassGLRenderer(resolve: OffscreenGLContext.resolve)
        defer { glass.close() }

        var errors = [CChar](repeating: 0, count: 512)
        let cap = errors.count
        let passes = try #require(rune_gl_pass_open(OffscreenGLContext.resolve, &errors, cap))
        defer { rune_gl_pass_close(passes) }

        let w = Self.width
        let h = Self.height
        let checker = Self.checkerPixels()
        let flipped = (0..<h).reversed().flatMap { checker[($0 * w * 4)..<(($0 + 1) * w * 4)] }
        let backdrop = rune_gl_pass_texture(passes, RuneGLPassRGBA8, Int32(w), Int32(h), flipped, 1, &errors, cap)
        try #require(backdrop != 0)
        defer { rune_gl_pass_delete_texture(passes, backdrop) }

        func render(dispersion: Float) throws -> [UInt8] {
            let slab = Glass.rounded(16.0, 12.0, 64.0, 56.0, radius: 14.0)
                .thickness(24.0)
                .bevel(12.0)
                .dispersion(dispersion)
            let frame = try context.withFramebuffer(width: w, height: h) {
                try glass.render(
                    glass: [slab],
                    lights: [],
                    settings: GlassSettings(),
                    width: w,
                    height: h,
                    backdrop: backdrop
                )
            }
            return frame.rgba
        }

        let oneRay = try render(dispersion: 0.0)
        let spectral = try render(dispersion: 2e-5)
        let fringed = try render(dispersion: 0.03)

        #expect(
            Self.maxDiff(oneRay, fringed) > 8,
            "the GL scene doesn't show dispersion, so it can't tell the paths apart"
        )
        let diff = Self.maxDiff(oneRay, spectral)
        #expect(diff <= 2, "GL glass without dispersion drifted from the spectral path by \(diff)/255")
    }
    #endif
}

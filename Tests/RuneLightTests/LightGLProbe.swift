#if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
import CRuneGL
import Rune
@testable import RuneLight
import Testing

/// Test textures and readback in top-down coordinates. Keeps the GL context
/// current until all sampled textures and framebuffers have been released.
final class LightGLProbe {
    private let context: OffscreenGLContext
    private let passes: OpaquePointer
    private var inputs: [UInt32] = []
    private var outputs: [RuneGLPassTarget] = []
    var width, height: Int

    init(_ width: Int = 64, _ height: Int = 64) throws {
        let ctx = try OffscreenGLContext()
        var error = [CChar](repeating: 0, count: 512)
        guard let device = rune_gl_pass_open(OffscreenGLContext.resolve, &error, 512) else {
            ctx.close()
            throw LightGLRenderer.error(error)
        }
        context = ctx
        passes = device
        self.width = width
        self.height = height
    }

    deinit {
        for texture in inputs { rune_gl_pass_delete_texture(passes, texture) }
        for var target in outputs { rune_gl_pass_delete_target(passes, &target) }
        rune_gl_pass_close(passes)
        context.close()
    }

    func input(_ pixel: (Int, Int) -> SIMD4<Float>) throws -> UInt32 {
        var data = [SIMD4<Float>]()
        data.reserveCapacity(width * height)
        for y in (0..<height).reversed() {
            for x in 0..<width { data.append(pixel(x, y)) }
        }
        var error = [CChar](repeating: 0, count: 512)
        let texture = data.withUnsafeBytes {
            rune_gl_pass_texture(passes, RuneGLPassRGBA16F, Int32(width), Int32(height), $0.baseAddress,
                                 1, &error, 512)
        }
        guard texture != 0 else { throw LightGLRenderer.error(error) }
        inputs.append(texture)
        return texture
    }

    func target(_ format: RuneGLPassFormat = RuneGLPassRGBA16F) throws -> RuneGLPassTarget {
        var output = RuneGLPassTarget()
        var error = [CChar](repeating: 0, count: 512)
        guard rune_gl_pass_target(passes, format, Int32(width), Int32(height), 1, &output, &error, 512) != 0 else {
            throw LightGLRenderer.error(error)
        }
        outputs.append(output)
        return output
    }

    func read(_ target: RuneGLPassTarget, topDown: Bool = true) throws -> (Int, Int) -> SIMD4<Float> {
        let w = Int(target.width), h = Int(target.height)
        var rgba = [Float](repeating: 0, count: w * h * 4)
        var error = [CChar](repeating: 0, count: 512)
        guard rune_gl_pass_read_float(passes, target, &rgba, w * h * 4, &error, 512) != 0 else {
            throw LightGLRenderer.error(error)
        }
        return { x, y in
            let row = topDown ? h - 1 - y : y
            let i = (row * w + x) * 4
            return SIMD4(rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3])
        }
    }

    func read8(_ target: RuneGLPassTarget) throws -> (Int, Int) -> SIMD4<UInt8> {
        let w = Int(target.width), h = Int(target.height)
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        var error = [CChar](repeating: 0, count: 512)
        guard rune_gl_pass_read(passes, target, &rgba, w * h * 4, &error, 512) != 0 else {
            throw LightGLRenderer.error(error)
        }
        return { x, y in
            let i = ((h - 1 - y) * w + x) * 4
            return SIMD4(rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3])
        }
    }
}
#endif

#if !canImport(Metal) && canImport(CRuneOffscreenGL)
import CRuneGL

/// A scratch attachment keeps the source level and destination from aliasing
/// while a fragment is sampled. Smaller levels reuse the same allocation.
final class GLMipmapBackend {
    private let device: GpuFrameDevice
    private var programs: [GpuTextureFormat: OpaquePointer] = [:]
    var cachedPipelineCount: Int { programs.count }

    init(device: GpuFrameDevice) { self.device = device }

    deinit {
        guard !programs.isEmpty else { return }
        let valid = (try? device.renderer.context.makeCurrent()) != nil
        for program in programs.values { rune_gl_pass_delete_program(valid ? device.pass : nil, program) }
    }

    private func pipeline(_ format: GpuTextureFormat) throws -> OpaquePointer {
        if let program = programs[format] { return program }
        let vertex = """
        out vec2 uv;
        void main() {
            uv = vec2(float(gl_VertexID & 1), float((gl_VertexID >> 1) & 1));
            gl_Position = vec4(uv * 2.0 - 1.0, 0.0, 1.0);
        }
        """
        let fragment = """
        in vec2 uv;
        out vec4 color;
        uniform sampler2D uTex0;
        layout(std140) uniform RunePass { vec4 level; };
        void main() { color = textureLod(uTex0, uv, level.x); }
        """
        var error = [CChar](repeating: 0, count: 512)
        guard let program = rune_gl_pass_program(device.pass, vertex, fragment, &error, 512) else {
            throw GpuFrameDevice.glError(error)
        }
        programs[format] = program
        return program
    }

    func generate(_ texture: GpuFrameTexture) throws {
        guard device === texture.device else { throw MipmapError.deviceMismatch }
        guard try MipmapGenerator.selectStrategy(
            nativeMetal: false, format: texture.format, dimension: .d2, sampleCount: 1,
            mipLevelCount: UInt32(texture.mipLevelCount), usage: texture.usage, features: []
        ) != nil else { return }
        try device.renderer.context.makeCurrent()
        guard let handle = device.renderer.gl.handle else { throw MipmapError.invalidTexture }
        let previous = rune_gl_draw_framebuffer(handle)
        defer { rune_gl_bind_draw_framebuffer(handle, previous) }
        let pass = device.pass
        let program = try pipeline(texture.format)
        var error = [CChar](repeating: 0, count: 512)
        var scratch = RuneGLPassTarget()
        guard rune_gl_pass_target(pass, GpuFrameTexture.glFormat(texture.format),
                                  Int32(max(1, texture.width >> 1)), Int32(max(1, texture.height >> 1)),
                                  0, &scratch, &error, 512) != 0 else { throw GpuFrameDevice.glError(error) }
        defer { rune_gl_pass_delete_target(pass, &scratch) }
        let blend = texture.format.isSRGB ? RuneGLPassReplaceSRGB : RuneGLPassReplace
        var input = texture.glTexture
        for mip in 1..<texture.mipLevelCount {
            scratch.width = Int32(max(1, texture.width >> mip))
            scratch.height = Int32(max(1, texture.height >> mip))
            var level = SIMD4<Float>(Float(mip - 1), 0, 0, 0)
            guard rune_gl_pass_draw(pass, program, scratch.framebuffer, scratch.width, scratch.height,
                                    &input, 1, &level, MemoryLayout.size(ofValue: level), blend, &error, 512) != 0,
                  rune_gl_pass_copy_mip(pass, scratch, input, Int32(mip), &error, 512) != 0 else {
                throw GpuFrameDevice.glError(error)
            }
        }
    }
}
#endif

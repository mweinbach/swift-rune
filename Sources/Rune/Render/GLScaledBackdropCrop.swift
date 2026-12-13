#if canImport(CRuneGL)
import CRuneGL

/// Copy one texel per destination pixel, compositing over the user's
/// existing target when requested. GL framebuffer row zero is the bottom.
final class GLScaledBackdropCrop {
    private let device: OpaquePointer
    private let program: OpaquePointer

    private static func failure(_ error: [CChar]) -> SubtreeCaptureError {
        SubtreeCaptureError(String(decoding: error.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
    }

    init(resolve: RuneGLResolve) throws {
        var error = [CChar](repeating: 0, count: 512)
        guard let device = rune_gl_pass_open(resolve, &error, 512) else { throw Self.failure(error) }
        self.device = device
        let vertex = """
        void main() {
            vec2 xy = vec2(float(gl_VertexID & 1), float(gl_VertexID >> 1));
            gl_Position = vec4(xy * 2.0 - 1.0, 0.0, 1.0);
        }
        """
        let fragment = """
        uniform highp sampler2D uTex0;
        layout(std140) uniform RunePass { ivec4 pad; };
        out vec4 color;
        void main() {
            color = texelFetch(uTex0, ivec2(gl_FragCoord.xy) + pad.xw, 0);
        }
        """
        guard let program = rune_gl_pass_program(device, vertex, fragment, &error, 512) else {
            rune_gl_pass_close(device)
            throw Self.failure(error)
        }
        self.program = program
    }

    func release(current: Bool) {
        rune_gl_pass_delete_program(current ? device : nil, program)
        if current { rune_gl_pass_close(device) } else { rune_gl_pass_abandon(device) }
    }

    func draw(padded: ScaledPaint, original: ScaledPaint, renderer: PortableGLRenderer,
              framebuffer: UInt32, format: GpuTextureFormat, load: ScaledTargetLoad) throws {
        guard let handle = renderer.handle else { throw SubtreeCaptureError("GL renderer is closed") }
        let previous = rune_gl_draw_framebuffer(handle)
        defer { rune_gl_bind_draw_framebuffer(handle, previous) }
        let srgb = format == .rgba8UnormSrgb || format == .bgra8UnormSrgb
        let storage: RuneGLPassFormat
        switch format {
        case .rgba16Float: storage = RuneGLPassRGBA16F
        case .rgb10a2Unorm: storage = RuneGLPassRGB10A2
        default: storage = srgb ? RuneGLPassSRGBA8 : RuneGLPassRGBA8
        }
        var error = [CChar](repeating: 0, count: 512)
        var target = RuneGLPassTarget()
        guard rune_gl_pass_target(device, storage, Int32(padded.frame.width), Int32(padded.frame.height),
                                  0, &target, &error, 512) != 0 else { throw Self.failure(error) }
        defer { rune_gl_pass_delete_target(device, &target) }
        let start: ScaledTargetLoad = load.loadsContents ? .clear(.zero) : load
        let frame = try padded.prepareScaled(load: start)
        try renderer.drawCaptureFrame(frame, framebuffer: target.framebuffer, format: format, load: start, hook: nil)
        let blend = load.loadsContents ? (srgb ? RuneGLPassPremultipliedOverSRGB : RuneGLPassPremultipliedOver)
                                       : (srgb ? RuneGLPassReplaceSRGB : RuneGLPassReplace)
        var pad = original.backdropPad
        var texture = target.texture
        guard rune_gl_pass_draw(device, program, framebuffer, Int32(original.frame.width), Int32(original.frame.height),
                                &texture, 1, &pad, MemoryLayout<SIMD4<UInt32>>.stride, blend, &error, 512) != 0
        else { throw Self.failure(error) }
    }
}
#endif

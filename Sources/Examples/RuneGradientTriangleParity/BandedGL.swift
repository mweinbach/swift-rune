// crates/rune/examples/gradient_triangle_parity/pipeline.rs
#if os(Linux) || os(Windows)
import CRuneGL
import Foundation
import Rune

final class BandedPipeline {
    private let device: GpuFrameDevice
    private let pass: OpaquePointer
    private let program: OpaquePointer
    // 16 bytes of globals and 127 instances fit in the 16 KiB minimum
    // std140 block size. Preserve integer clip words, including NaN patterns.
    private static let batch = 127

    init(device: GpuFrameDevice, format: GpuTextureFormat) throws {
        self.device = device
        guard let url = DefaultFonts.resourceBundle.url(forResource: "frame.frag", withExtension: nil, subdirectory: "GL")
        else { throw ProbeFailure("Missing Rune frame.frag") }
        let source = try String(contentsOf: url, encoding: .utf8)
        let clip = try BandShader.section(source, from: "// Rune clip begin", to: "// Rune clip end")
        let edges = try BandShader.section(source, from: "float edge_fn(", to: "vec4 srgb_encode(")
        let vertex = """
        struct Triangle {
            vec4 rect, radii, fill, border, params, uv, clip;
            uvec4 fade;
        };
        layout(std140) uniform RunePass {
            vec4 globals;
            Triangle instances[\(Self.batch)];
        };
        flat out vec4 vGlobals, vRadii, vFill, vBorder, vParams, vUV, vClip;
        flat out uvec4 vFade;
        void main() {
            Triangle t = instances[gl_InstanceID];
            vec2 lo = t.rect.xy - vec2(1.0);
            vec2 hi = lo + (t.rect.zw + vec2(2.0));
            lo = max(lo, t.clip.xy - vec2(1.0));
            hi = min(hi, t.clip.zw + vec2(1.0));
            if (any(lessThanEqual(t.clip.zw, t.clip.xy)) || any(lessThanEqual(hi, lo))) hi = lo;
            vec2 screen = vec2((gl_VertexID & 1) != 0 ? hi.x : lo.x, gl_VertexID > 1 ? hi.y : lo.y);
            gl_Position = vec4(screen.x / globals.x * 2.0 - 1.0, 1.0 - screen.y / globals.y * 2.0, 0.0, 1.0);
            vGlobals = globals;
            vRadii = t.radii;
            vFill = t.fill;
            vBorder = t.border;
            vParams = t.params;
            vUV = t.uv;
            vClip = t.clip;
            vFade = t.fade;
        }
        """
        let fragment = """
        flat in vec4 vGlobals, vRadii, vFill, vBorder, vParams, vUV, vClip;
        flat in uvec4 vFade;
        out vec4 color;
        \(clip)
        \(edges)
        #define float2 vec2
        #define float4 vec4
        \(BandShader.interpolation)
        void main() {
            vec2 screen = vec2(gl_FragCoord.x, vGlobals.y - gl_FragCoord.y);
            uint bits = uint(max(vParams.x, 0.0) + 0.5);
            float cov = triangle_fn(screen, vRadii.xy, vRadii.zw, vUV.xy, bits & 7u);
            vec4 fill = band_color(screen, vParams, vUV, vFill, vBorder, bits);
            color = (fill * cov) * clip_alpha_stops(screen, vClip, vFade, vGlobals.zw);
        }
        """
        var error = [CChar](repeating: 0, count: 4096)
        guard let handle = rune_gl_pass_open(OffscreenGLContext.resolve, &error, 4096) else {
            throw Self.failure(error)
        }
        guard let shader = rune_gl_pass_program(handle, vertex, fragment, &error, 4096) else {
            rune_gl_pass_close(handle)
            throw Self.failure(error)
        }
        pass = handle
        program = shader
    }

    deinit {
        rune_gl_pass_delete_program(pass, program)
        rune_gl_pass_close(pass)
    }

    private static func failure(_ buffer: [CChar]) -> ProbeFailure {
        ProbeFailure(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }

    func render(_ instances: [RenderInstance], into target: GpuFrameTexture,
                clear: RGBA, stops: Point2) throws -> [UInt8] {
        precondition(device === target.device && MemoryLayout<RenderInstance>.stride == 128)
        let w = Int32(target.width), h = Int32(target.height)
        let blend = target.format.isSRGB ? RuneGLPassPremultipliedOverSRGB : RuneGLPassPremultipliedOver
        let dst = RuneGLPassTarget(texture: target.glTexture, framebuffer: target.glFramebuffer, width: w, height: h)
        var error = [CChar](repeating: 0, count: 4096)
        var words = [RGBA](repeating: .zero, count: 1 + Self.batch * 8)
        words[0] = RGBA(Float(w), Float(h), stops.x, stops.y)
        func draw(_ count: Int) throws {
            let ok = words.withUnsafeBytes { bytes in
                rune_gl_pass_draw_instances(pass, program, dst.framebuffer, w, h, nil, 0,
                                            bytes.baseAddress, bytes.count, blend, Int32(count), &error, 4096)
            }
            guard ok != 0 else { throw Self.failure(error) }
        }
        // Select the attachment's framebuffer transfer function before clearing.
        try draw(0)
        rune_gl_pass_clear(pass, dst, clear.x, clear.y, clear.z, clear.w)
        for start in stride(from: 0, to: instances.count, by: Self.batch) {
            let end = min(instances.count, start + Self.batch)
            words.withUnsafeMutableBytes { dst in
                instances[start..<end].withUnsafeBytes { src in
                    dst.baseAddress!.advanced(by: 16).copyMemory(from: src.baseAddress!, byteCount: src.count)
                }
            }
            try draw(end - start)
        }
        return try target.readRaw()
    }
}
#endif

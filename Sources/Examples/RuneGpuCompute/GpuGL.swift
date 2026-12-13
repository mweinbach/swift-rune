#if canImport(CRuneGL) && !canImport(Metal)
import CRuneGL
import Rune

private let patternSource = """
vec4 pattern(vec2 id, float height, float t) {
    vec2 p = id / height;
    float v = sin(p.x * 9.0 + t) + sin((p.y * 7.0 - t) * 1.3)
            + sin((p.x + p.y) * 6.0 + t * 0.7);
    return vec4(0.5 + 0.5 * cos(vec3(0.0, 2.1, 4.2) + v * 1.7), 1.0);
}
"""

/// Use native indirect compute on GL 4.3 / GLES 3.1. A baseline GL 3.3
/// driver can rasterize the same texels with a fragment pass instead.
private final class IndirectPattern {
    typealias Name = UInt32
    typealias Generate = @convention(c) (Int32, UnsafeMutablePointer<Name>?) -> Void
    typealias Delete = @convention(c) (Int32, UnsafePointer<Name>?) -> Void
    typealias Bind = @convention(c) (Name, Name) -> Void
    typealias Action = @convention(c) (Name) -> Void
    typealias Group = @convention(c) (Name, Name, Name) -> Void
    typealias Image = @convention(c) (Name, Name, Int32, UInt8, Int32, Name, Name) -> Void
    typealias Map = @convention(c) (Name, Int, Int, Name) -> UnsafeMutableRawPointer?
    private let bind: Bind
    private let bindBase: Group
    private let bindImage: Image
    private let use: Action
    private let uniform: @convention(c) (Int32, Float) -> Void
    private let dispatch: Group
    private let indirect: @convention(c) (Int) -> Void
    private let barrier: Action
    private let deleteProgram: Action
    private let deleteBuffer: Delete
    private let deleteTexture: Delete
    private let map: Map
    private let unmap: @convention(c) (Name) -> UInt8
    private var sizes: Name = 0
    private var draw: Name = 0
    private var counts: Name = 0
    private(set) var texture: Name = 0
    private(set) var observed: GpuComputeDispatchCounts?

    init(_ target: OpenGLCompositorTarget) throws {
        func load<T>(_ name: String) throws -> T {
            guard let ptr = name.withCString({ target.resolve($0) }) else {
                throw CompositorError.effectPassUnavailable
            }
            return unsafeBitCast(ptr, to: T.self)
        }
        let version: @convention(c) (Name) -> UnsafePointer<CChar>? = try load("glGetString")
        guard let v = version(0x1F02) else { throw CompositorError.effectPassUnavailable }
        let text = String(cString: v)
        let es = text.hasPrefix("OpenGL ES")
        let number = text.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber || $0 == "." })
        let components = number.split(separator: ".").compactMap { Int($0) }
        guard components.count >= 2, components[0] * 10 + components[1] >= (es ? 31 : 43) else {
            throw CompositorError.effectPassUnavailable
        }
        bind = try load("glBindBuffer")
        bindBase = try load("glBindBufferBase")
        bindImage = try load("glBindImageTexture")
        use = try load("glUseProgram")
        uniform = try load("glUniform1f")
        dispatch = try load("glDispatchCompute")
        indirect = try load("glDispatchComputeIndirect")
        barrier = try load("glMemoryBarrier")
        deleteProgram = try load("glDeleteProgram")
        deleteBuffer = try load("glDeleteBuffers")
        deleteTexture = try load("glDeleteTextures")
        map = try load("glMapBufferRange")
        unmap = try load("glUnmapBuffer")
        let createShader: @convention(c) (Name) -> Name = try load("glCreateShader")
        let source: @convention(c) (Name, Int32, UnsafePointer<UnsafePointer<CChar>?>?, UnsafePointer<Int32>?) -> Void = try load("glShaderSource")
        let compile: Action = try load("glCompileShader")
        let deleteShader: Action = try load("glDeleteShader")
        let create: @convention(c) () -> Name = try load("glCreateProgram")
        let attach: Bind = try load("glAttachShader")
        let link: Action = try load("glLinkProgram")
        let status: @convention(c) (Name, Name, UnsafeMutablePointer<Int32>?) -> Void = try load("glGetProgramiv")
        let genBuffer: Generate = try load("glGenBuffers")
        let allocate: @convention(c) (Name, Int, UnsafeRawPointer?, Name) -> Void = try load("glBufferData")
        let genTexture: Generate = try load("glGenTextures")
        let bindTexture: Bind = try load("glBindTexture")
        let storage: @convention(c) (Name, Int32, Name, Int32, Int32) -> Void = try load("glTexStorage2D")
        let parameter: @convention(c) (Name, Name, Int32) -> Void = try load("glTexParameteri")
        let size = GpuComputeGfx.textureSize
        func program(_ body: String) throws -> Name {
            let shader = createShader(0x91B9)
            defer { deleteShader(shader) }
            let prefix = es ? "#version 310 es\nprecision highp float;\nprecision highp int;\n" : "#version 430 core\n"
            (prefix + body).withCString { s in
                var p: UnsafePointer<CChar>? = s
                source(shader, 1, &p, nil)
            }
            compile(shader)
            let result = create()
            attach(result, shader)
            link(result)
            var linked: Int32 = 0
            status(result, 0x8B82, &linked)
            guard linked != 0 else {
                deleteProgram(result)
                throw CompositorError.effectPassUnavailable
            }
            return result
        }
        sizes = try program("""
        layout(local_size_x=1) in;
        layout(std430, binding=0) buffer Counts { uint x; uint y; uint z; };
        void main() { x = (\(size.x)u + 7u) / 8u; y = (\(size.y)u + 7u) / 8u; z = 1u; }
        """)
        draw = try program("""
        layout(local_size_x=8, local_size_y=8) in;
        layout(rgba8, binding=0) writeonly uniform highp image2D image;
        layout(location=0) uniform float clockTime;
        \(patternSource)
        void main() {
            ivec2 id = ivec2(gl_GlobalInvocationID.xy);
            ivec2 size = imageSize(image);
            if (all(lessThan(id, size))) imageStore(image, id, pattern(vec2(id), float(size.y), clockTime));
        }
        """)
        genBuffer(1, &counts)
        bind(0x90D2, counts)
        allocate(0x90D2, 12, nil, 0x88E8)
        bind(0x90D2, 0)
        genTexture(1, &texture)
        bindTexture(0x0DE1, texture)
        storage(0x0DE1, 1, 0x8058, Int32(size.x), Int32(size.y))
        parameter(0x0DE1, 0x2801, 0x2601)
        parameter(0x0DE1, 0x2800, 0x2601)
        parameter(0x0DE1, 0x2802, 0x812F)
        parameter(0x0DE1, 0x2803, 0x812F)
        bindTexture(0x0DE1, 0)
        guard counts != 0 && texture != 0 else { throw CompositorError.effectPassUnavailable }
    }

    func encode(_ time: Float) {
        use(sizes)
        bindBase(0x90D2, 0, counts) // SHADER_STORAGE_BUFFER
        dispatch(1, 1, 1)
        barrier(0x40 | 0x2000) // COMMAND and SHADER_STORAGE
        use(draw)
        uniform(0, time)
        bindImage(0, texture, 0, 0, 0, 0x88B9, 0x8058)
        bind(0x90EE, counts) // DISPATCH_INDIRECT_BUFFER
        indirect(0)
        barrier(0x8 | 0x20 | 0x200) // texture fetch, image access and buffer update
        // The texture size never changes. Inspect the three words only once.
        if observed == nil, let p = map(0x90EE, 0, 12, 1) {
            let words = p.assumingMemoryBound(to: UInt32.self)
            let result = GpuComputeDispatchCounts(x: words[0], y: words[1], z: words[2])
            if unmap(0x90EE) != 0 { observed = result }
        }
        bind(0x90EE, 0)
        bindBase(0x90D2, 0, 0)
        bindImage(0, 0, 0, 0, 0, 0x88B9, 0x8058)
        use(0)
    }

    var lost = false

    deinit {
        guard !lost else { return }
        deleteBuffer(1, &counts)
        deleteTexture(1, &texture)
        if sizes != 0 { deleteProgram(sizes) }
        if draw != 0 { deleteProgram(draw) }
    }
}

final class PatternGL {
    private let device: OpaquePointer
    private let paintProgram: OpaquePointer
    private let compute: IndirectPattern?
    private var raster: OpaquePointer?
    private var fallback = RuneGLPassTarget()

    init(_ target: OpenGLCompositorTarget) throws {
        var error = [CChar](repeating: 0, count: 1024)
        let n = error.count
        guard let device = rune_gl_pass_open(target.resolve, &error, n) else { throw CompositorError.effectPassUnavailable }
        self.device = device
        let vertex = """
        void main() {
            vec2 uv = vec2(float(gl_VertexID & 1), float(gl_VertexID >> 1));
            gl_Position = vec4(uv * 2.0 - 1.0, 0.0, 1.0);
        }
        """
        let paint = """
        layout(std140) uniform RunePass { vec4 box; vec4 frame; vec4 clip; };
        uniform sampler2D uTex0;
        out vec4 color;
        void main() {
            vec2 p = vec2(gl_FragCoord.x, frame.y - gl_FragCoord.y);
            if (any(lessThan(p, clip.xy)) || any(greaterThanEqual(p, clip.zw))) discard;
            vec2 uv = (p - box.xy) / box.zw;
            if (any(lessThan(uv, vec2(0.0))) || any(greaterThanEqual(uv, vec2(1.0)))) discard;
            vec3 c = texture(uTex0, uv).rgb;
            if (frame.z < 0.5) c = pow(max(c, vec3(0.0)), vec3(2.2));
            color = vec4(c * frame.w, frame.w);
        }
        """
        guard let paintProgram = rune_gl_pass_program(device, vertex, paint, &error, n) else {
            rune_gl_pass_close(device)
            throw CompositorError.effectPassUnavailable
        }
        self.paintProgram = paintProgram
        compute = try? IndirectPattern(target)
        if compute == nil {
            let fragment = """
            layout(std140) uniform RunePass { vec4 params; };
            out vec4 color;
            \(patternSource)
            void main() { color = pattern(floor(gl_FragCoord.xy), params.y, params.z); }
            """
            let size = GpuComputeGfx.textureSize
            raster = rune_gl_pass_program(device, vertex, fragment, &error, n)
            guard raster != nil, rune_gl_pass_target(device, RuneGLPassRGBA8, Int32(size.x), Int32(size.y),
                1, &fallback, &error, n) != 0 else { throw CompositorError.effectPassUnavailable }
        }
    }

    var indirectCounts: GpuComputeDispatchCounts? { compute?.observed }
    var usesCompute: Bool { compute != nil }

    func encode(_ time: Float) throws {
        if let compute { compute.encode(time); return }
        var error = [CChar](repeating: 0, count: 1024)
        let n = error.count
        var previous = RuneGLPassTarget()
        previous.framebuffer = rune_gl_pass_current_framebuffer(device)
        defer { rune_gl_pass_bind_target(device, previous) }
        var params = SIMD4(Float(fallback.width), Float(fallback.height), time, 0)
        guard rune_gl_pass_draw(device, raster, fallback.framebuffer, fallback.width, fallback.height, nil, 0,
            &params, 16, RuneGLPassReplace, &error, n) != 0 else { throw CompositorError.effectPassUnavailable }
    }

    func paint(_ pass: CompositorEffectPass) throws {
        guard let target = pass.openGL else { throw CompositorError.effectPassUnavailable }
        let (w, h) = target.pixelSize
        let site = pass.site
        let rect = site.instance.rect
        let box = SIMD4(rect.x - site.origin.x, rect.y - site.origin.y, rect.z, rect.w)
        let r = SIMD4<Float>(site.scissor)
        let values = [box, SIMD4(Float(w), Float(h), site.srgbBlend ? 1 : 0, site.opacity),
                      SIMD4(r.x, r.y, r.x + r.z, r.y + r.w)]
        var texture = compute?.texture ?? fallback.texture
        var error = [CChar](repeating: 0, count: 1024)
        let n = error.count
        let ok = values.withUnsafeBytes { bytes in
            rune_gl_pass_draw(device, paintProgram, target.framebuffer, Int32(w), Int32(h), &texture, 1,
                bytes.baseAddress, bytes.count, RuneGLPassPremultipliedOver, &error, n)
        }
        guard ok != 0 else { throw CompositorError.effectPassUnavailable }
    }

    private var lost = false

    func abandon() {
        lost = true
        compute?.lost = true
    }

    deinit {
        if lost {
            rune_gl_pass_delete_program(nil, raster)
            rune_gl_pass_delete_program(nil, paintProgram)
            rune_gl_pass_abandon(device)
            return
        }
        rune_gl_pass_delete_target(device, &fallback)
        rune_gl_pass_delete_program(device, raster)
        rune_gl_pass_delete_program(device, paintProgram)
        rune_gl_pass_close(device)
    }
}
#endif

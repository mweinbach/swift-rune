import Foundation
import RuneRef
#if canImport(simd)
import simd
#endif

// MARK: - Per-element custom fragment shaders (`el/shader.rs`, `render/element_shader.rs`, upstream 06df7e80e)

/// Maximum number of `Float` uniform scalars a custom element shader can receive
/// (16 `float4`/`vec4<f32>` slots = 256 bytes, `MAX_SHADER_UNIFORM_FLOATS`).
public let maxShaderUniformFloats = 64

/// Maximum number of auxiliary pixel inputs in a fragment shader.
public let maxShaderTextures = 4

/// During compilation, present either the source layer or transparent pixels.
/// A rejected shader always falls back to the unshaded source.
public enum ShaderPending: UInt8, Sendable, Hashable, Codable {
    case unshaded = 0, hidden
}

/// A resolved atlas sampling window. Rectangles are x/y/width/height in texels
/// or in physical pixels relative to the element's top left, respectively.
public struct ElementShaderTexture: Sendable, Equatable {
    public var page: UInt32?
    public var atlasUV: SIMD4<Float>
    public var placeRect: SIMD4<Float>
    public var size: SIMD2<Float>
    public var flags: UInt32
    public var contentTag: SIMD2<UInt64>

    public init(
        page: UInt32? = nil, atlasUV: SIMD4<Float> = .zero, placeRect: SIMD4<Float> = .zero,
        size: SIMD2<Float> = .zero, flags: UInt32 = 0, contentTag: SIMD2<UInt64> = .zero
    ) {
        self.page = page
        self.atlasUV = atlasUV
        self.placeRect = placeRect
        self.size = size
        self.flags = flags
        self.contentTag = contentTag
    }
}

/// The 48-byte shader-visible portion of an auxiliary texture binding.
@frozen public struct ShaderTexUniform: Sendable, Equatable {
    public var atlasUV: SIMD4<Float>
    public var placeRect: SIMD4<Float>
    public var size: SIMD2<Float>
    public var flags: UInt32
    public var padding: UInt32 = 0

    public init(_ slot: ElementShaderTexture = .init()) {
        atlasUV = slot.atlasUV
        placeRect = slot.placeRect
        size = slot.size
        flags = slot.flags
    }
}

internal struct ShaderTexture: Equatable, Sendable {
    let pixels: Pixels
    let fit: SurfaceFit?
    static func == (a: Self, b: Self) -> Bool { a.pixels === b.pixels && a.fit == b.fit }
}

/// Maximum size in bytes of caller uniform data passed to a custom element shader
/// (`MAX_SHADER_UNIFORM_BYTES`).
public let maxShaderUniformBytes = maxShaderUniformFloats * 4

/// Sentinel placed in a `KIND_LAYER` marker's `params.w` when the layer carries a custom element
/// shader (distinct from `0` plain layers and `1` `El.cache` layers, `LAYER_SHADER_PARAM`).
public let layerShaderParam: Float = 2.0

/// Maximum number of compiled element-shader pipelines retained per renderer (`MAX_SHADER_PIPELINES`).
public let maxShaderPipelines = 64

/// Source language of a `ShaderSpec`.
///
/// Swift Rune accepts WGSL plus native MSL on Metal.
/// - `.wgsl`: the upstream contract (the source is appended after `elementShaderPreludeWGSL`).
///   On Metal it is translated to MSL by `WGSLToMSL`, which covers the common fragment subset
///   (functions, `let`/`var`/`const`, structs, `if`/`for`/`while`/`loop`, vector/matrix types,
///   `textureSample*`, the Rune prelude helpers). Shaders using unsupported constructs (pointers,
///   `switch`, `continuing`, storage bindings) fail translation and draw unshaded,
///   exactly like an upstream WGSL validation failure.
/// - `.msl`: native Metal Shading Language appended after `elementShaderPreludeMSL`. The entry
///   point is a plain function `float4 fs_main(thread const RuneEnv& rune_env, RuneShaderIn in)`
///   and the helpers take the environment first (`rune_sample(rune_env, in.uv)`,
///   `rune_param(rune_env, 0u)`, `rune_env.u->time`). See `elementShaderPreludeMSL`.
public enum ShaderLanguage: String, Sendable, Hashable, Codable {
    case wgsl
    case msl
}

/// Content-addressed fragment shader specification for `ElementShader` (`ShaderSpec`).
///
/// Construct once and reuse across frames. The GPU pipeline cache keys on `contentHash`, so
/// distinct specs with identical source, entry point and language share one compiled pipeline.
public struct ShaderSpec: Sendable, Hashable, CustomStringConvertible {
    /// Fragment shader source supplied by the caller (appended after Rune's prelude).
    public let source: String
    /// Fragment entry point function name (defaults to `"fs_main"`).
    public let entryPoint: String
    /// Source language (`.wgsl` like upstream, or native `.msl`).
    public let language: ShaderLanguage
    /// Content hash derived from the shader source, entry point and language.
    ///
    /// Little-endian prefix of the upstream BLAKE3 digest. Native MSL
    /// uses a separate language tag to keep the Swift extension distinct.
    public let contentHash: UInt64

    /// A WGSL fragment shader using the default `"fs_main"` entry point (`ShaderSpec::new`).
    public init(_ source: String) {
        self.init(source, entryPoint: "fs_main", language: .wgsl)
    }

    /// A fragment shader with a custom entry point (`ShaderSpec::with_entry_point`).
    public init(_ source: String, entryPoint: String, language: ShaderLanguage = .wgsl) {
        self.source = source
        self.entryPoint = entryPoint
        self.language = language
        self.contentHash = Self.hash(source: source, entryPoint: entryPoint, language: language)
    }

    /// `ShaderSpec::with_entry_point`.
    public static func withEntryPoint(_ source: String, _ entryPoint: String) -> ShaderSpec {
        ShaderSpec(source, entryPoint: entryPoint, language: .wgsl)
    }

    /// Resolve pipeline constants before hashing so each specialization
    /// has the same cache identity on WebGPU, OpenGL and Metal.
    public func specializing(_ constants: [String: Double]) throws -> Self {
        guard language == .wgsl else {
            throw ElementShaderSourceError("WGSL pipeline constants require a WGSL shader")
        }
        return try Self(WGSLToMSL.resolvingOverrides(source, constants: constants), entryPoint: entryPoint)
    }

    /// A native Metal Shading Language fragment shader (Swift extension; see `ShaderLanguage.msl`).
    public static func msl(_ source: String, entryPoint: String = "fs_main") -> ShaderSpec {
        ShaderSpec(source, entryPoint: entryPoint, language: .msl)
    }

    public static func == (lhs: ShaderSpec, rhs: ShaderSpec) -> Bool {
        lhs.contentHash == rhs.contentHash && lhs.language == rhs.language
            && lhs.entryPoint == rhs.entryPoint && lhs.source == rhs.source
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(contentHash)
    }

    public var description: String {
        "ShaderSpec(\(language.rawValue), entry: \(entryPoint), hash: \(String(contentHash, radix: 16)))"
    }

    static func hash(source: String, entryPoint: String, language: ShaderLanguage) -> UInt64 {
        var chunks = [Array("rune-element-shader-v1\0".utf8)]
        if language == .msl { chunks.append(Array("msl\0".utf8)) }
        chunks.append(Array(entryPoint.utf8))
        chunks.append([0])
        chunks.append(Array(source.utf8))
        let digest = Blake3.hash(chunks: chunks)
        return digest.prefix(8).reversed().reduce(0) { ($0 << 8) | UInt64($1) }
    }
}

extension ShaderSpec: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        self.init(value)
    }
}

/// Caller uniform parameters for an `ElementShader` (`ShaderUniforms`): up to
/// `maxShaderUniformFloats` scalars packed sequentially into `u_rune.params` (16 `vec4<f32>`), with
/// optional `Live` bindings that update at display rate without view rebuilds.
///
/// Float index `k` lives at `u_rune.params[k / 4][k % 4]` (or `rune_param(k)`). Values pushed
/// past capacity are ignored.
public struct ShaderUniforms: Sendable, Equatable {
    enum LiveUniformSource: Sendable {
        case f32(Live<Float>)
        case vec2(Live<Vec2>)
        case vec4(Live<SIMD4<Float>>)
        case color(Live<Color>)

        var source: LiveSource {
            switch self {
            case .f32(let v): return v.source
            case .vec2(let v): return v.source
            case .vec4(let v): return v.source
            case .color(let v): return v.source
            }
        }

        var lanes: Int {
            switch self {
            case .f32: return 1
            case .vec2: return 2
            case .vec4, .color: return 4
            }
        }

        func values() -> [Float] {
            switch self {
            case .f32(let v): return [v.get()]
            case .vec2(let v): let p = v.get(); return [p.x, p.y]
            case .vec4(let v): let p = v.get(); return [p.x, p.y, p.z, p.w]
            case .color(let v): let c = v.get(); return [c.r, c.g, c.b, c.a]
            }
        }

        var discriminant: Int {
            switch self {
            case .f32: return 0
            case .vec2: return 1
            case .vec4: return 2
            case .color: return 3
            }
        }
    }

    struct LiveUniformBinding: Sendable, Equatable {
        var offset: Int
        var value: LiveUniformSource

        static func == (lhs: LiveUniformBinding, rhs: LiveUniformBinding) -> Bool {
            lhs.offset == rhs.offset && lhs.value.discriminant == rhs.value.discriminant
                && lhs.value.source === rhs.value.source
        }
    }

    private(set) var values: [Float]
    private(set) var live: [LiveUniformBinding]

    /// An empty uniform block.
    public init() {
        values = []
        live = []
    }

    /// Number of `Float` scalars packed into this block (`0...64`).
    public var count: Int { values.count }
    /// Upstream-named alias of `count` (`len`).
    public var len: Int { values.count }
    /// Whether no uniform values have been added.
    public var isEmpty: Bool { values.isEmpty }
    /// Whether any slot is driven by a `Live` value.
    public var hasLive: Bool { !live.isEmpty }

    /// Appends one `Float` scalar.
    public func f32(_ value: Float) -> ShaderUniforms { pushing([value]) }
    /// Appends a 2-float pair.
    public func vec2(_ value: Vec2) -> ShaderUniforms { pushing([value.x, value.y]) }
    /// Appends a 2-float pair.
    public func vec2(_ x: Float, _ y: Float) -> ShaderUniforms { pushing([x, y]) }
    /// Appends a 4-float vector.
    public func vec4(_ value: SIMD4<Float>) -> ShaderUniforms { pushing([value.x, value.y, value.z, value.w]) }
    /// Appends a 4-float vector.
    public func vec4(_ x: Float, _ y: Float, _ z: Float, _ w: Float) -> ShaderUniforms { pushing([x, y, z, w]) }
    /// Appends a linear RGBA `Color` as four floats `[r, g, b, a]`.
    public func color(_ color: Color) -> ShaderUniforms { pushing([color.r, color.g, color.b, color.a]) }

    /// Appends raw little-endian bytes, zero-padded to a 4-byte multiple and truncated to the
    /// remaining capacity (`ShaderUniforms::bytes`).
    public func bytes(_ raw: [UInt8]) -> ShaderUniforms {
        var copy = self
        var i = 0
        while i < raw.count, copy.values.count < maxShaderUniformFloats {
            var word: UInt32 = 0
            for k in 0..<4 where i + k < raw.count {
                word |= UInt32(raw[i + k]) << (8 * UInt32(k))
            }
            copy.values.append(Float(bitPattern: word))
            i += 4
        }
        return copy
    }

    /// Appends a `Live<Float>` slot sampled every frame without rebuilding the view.
    public func liveF32(_ value: Live<Float>) -> ShaderUniforms { pushingLive(.f32(value)) }
    /// Appends a `Live<Vec2>` slot.
    public func liveVec2(_ value: Live<Vec2>) -> ShaderUniforms { pushingLive(.vec2(value)) }
    /// Appends a `Live<SIMD4<Float>>` slot.
    public func liveVec4(_ value: Live<SIMD4<Float>>) -> ShaderUniforms { pushingLive(.vec4(value)) }
    /// Appends a `Live<Color>` slot (linear `[r, g, b, a]`).
    public func liveColor(_ value: Live<Color>) -> ShaderUniforms { pushingLive(.color(value)) }

    private func pushing(_ more: [Float]) -> ShaderUniforms {
        var copy = self
        for v in more where copy.values.count < maxShaderUniformFloats {
            copy.values.append(v)
        }
        return copy
    }

    private func pushingLive(_ source: LiveUniformSource) -> ShaderUniforms {
        let start = values.count
        guard start + source.lanes <= maxShaderUniformFloats else { return self }
        var copy = self
        copy.values.append(contentsOf: source.values())
        copy.live.append(LiveUniformBinding(offset: start, value: source))
        return copy
    }

    /// Static floats overlaid with the latest values of every `Live` binding, in the 16 x `float4`
    /// layout uploaded to `u_rune.params`, plus the packed scalar count (`ShaderUniforms::resolve`).
    public func resolve() -> (params: [SIMD4<Float>], count: UInt32) {
        var flat = [Float](repeating: 0, count: maxShaderUniformFloats)
        for (i, v) in values.enumerated() { flat[i] = v }
        for binding in live {
            for (k, v) in binding.value.values().enumerated() where binding.offset + k < maxShaderUniformFloats {
                flat[binding.offset + k] = v
            }
        }
        let params = (0..<16).map { i in SIMD4<Float>(flat[i * 4], flat[i * 4 + 1], flat[i * 4 + 2], flat[i * 4 + 3]) }
        return (params, UInt32(values.count))
    }

    var liveSources: [LiveSource] { live.map(\.value.source) }

    public static func == (lhs: ShaderUniforms, rhs: ShaderUniforms) -> Bool {
        lhs.live == rhs.live && lhs.values.count == rhs.values.count
            && zip(lhs.values, rhs.values).allSatisfy { $0.bitPattern == $1.bitPattern }
    }
}

/// Custom fragment shader attachment for `El.shader` (`ElementShader`).
///
/// Isolates the element and its subtree into an offscreen premultiplied linear `rgba16Float`
/// texture, passes it to the fragment shader, and composites the result back with the element's
/// opacity, clip, rounded corners, blur and transform. Static shaders keep the runtime clock off
/// so resting windows draw nothing; `clock(true)` / `withClock()` opt into `u_rune.time`.
public struct ElementShader: Sendable, Equatable {
    /// Shader source and content key.
    public private(set) var spec: ShaderSpec
    /// Caller uniform parameters.
    public private(set) var uniformData: ShaderUniforms
    /// Whether this shader opted into the runtime clock (`u_rune.time`).
    public private(set) var usesClock: Bool
    public private(set) var pendingMode: ShaderPending = .unshaded
    internal private(set) var textures: [ShaderTexture] = []

    /// Number of populated input slots, up to four.
    public var textureCount: Int { textures.count }
    public var hasTextures: Bool { !textures.isEmpty }

    /// Bind the next input across the full element. Excess inputs are ignored.
    public func texture(_ pixels: Pixels) -> Self { addingTexture(pixels, fit: nil) }

    /// Bind an input using the element's image placement and filter.
    public func textureFit(_ pixels: Pixels, _ fit: SurfaceFit) -> Self {
        addingTexture(pixels, fit: fit)
    }

    private func addingTexture(_ pixels: Pixels, fit: SurfaceFit?) -> Self {
        guard textures.count < maxShaderTextures else { return self }
        var copy = self
        copy.textures.append(ShaderTexture(pixels: pixels, fit: fit))
        return copy
    }

    public func pending(_ mode: ShaderPending) -> Self {
        var copy = self
        copy.pendingMode = mode
        return copy
    }

    public func hideWhileCompiling() -> Self { pending(.hidden) }

    /// An element shader from a `ShaderSpec` (`ElementShader::new`).
    public init(_ spec: ShaderSpec) {
        self.spec = spec
        self.uniformData = ShaderUniforms()
        self.usesClock = false
    }

    /// An element shader from WGSL fragment source.
    public init(_ wgsl: String) {
        self.init(ShaderSpec(wgsl))
    }

    /// Replaces the caller uniform parameters.
    public func uniforms(_ uniforms: ShaderUniforms) -> ElementShader {
        var c = self; c.uniformData = uniforms; return c
    }

    /// Opts into or out of the runtime animation clock (`u_rune.time`).
    public func clock(_ enabled: Bool) -> ElementShader {
        var c = self; c.usesClock = enabled; return c
    }

    /// Shorthand for `clock(true)`.
    public func withClock() -> ElementShader { clock(true) }

    public func uniformF32(_ value: Float) -> ElementShader { uniforms(uniformData.f32(value)) }
    public func uniformVec2(_ value: Vec2) -> ElementShader { uniforms(uniformData.vec2(value)) }
    public func uniformVec4(_ value: SIMD4<Float>) -> ElementShader { uniforms(uniformData.vec4(value)) }
    public func uniformColor(_ color: Color) -> ElementShader { uniforms(uniformData.color(color)) }
    public func uniformBytes(_ raw: [UInt8]) -> ElementShader { uniforms(uniformData.bytes(raw)) }
    public func liveF32(_ value: Live<Float>) -> ElementShader { uniforms(uniformData.liveF32(value)) }
    public func liveVec2(_ value: Live<Vec2>) -> ElementShader { uniforms(uniformData.liveVec2(value)) }
    public func liveVec4(_ value: Live<SIMD4<Float>>) -> ElementShader { uniforms(uniformData.liveVec4(value)) }
    public func liveColor(_ value: Live<Color>) -> ElementShader { uniforms(uniformData.liveColor(value)) }

    /// Whether any uniform parameter is backed by a `Live` value.
    public var hasLive: Bool { uniformData.hasLive }

    var liveSources: [LiveSource] { uniformData.liveSources }
}

extension RenderExtrasKey {
    static let elementShader = "rune.render.elementShader"
}

extension El {
    /// Runs a custom fragment shader over this element and its rendered subtree (`El::shader`).
    ///
    /// Rune isolates the subtree into an offscreen premultiplied linear `rgba16Float` texture, runs
    /// the caller's fragment entry point (default `fs_main`) with the upstream prelude
    /// (`t_src`, `s_src`, `u_rune` with `size`, `pixel_size`, `layer_offset`, `layer_size`,
    /// `scale`, `time`, `param_count`, `params`; helpers `rune_sample`, `rune_sample_srgb`,
    /// `rune_src_uv`, `rune_to_srgb`, `rune_from_srgb`, `rune_linear_to_srgb`,
    /// `rune_srgb_to_linear`, `rune_param`), and composites the shaded output back with the
    /// element's clip, rounded corners, opacity, blur and transform. When shaders cannot run
    /// (`CpuPainter`, OpenGL/WebGL, layer isolation unavailable, or translation/compilation
    /// failure) the element draws unshaded.
    public func shader(_ shader: ElementShader) -> Self {
        var copy = self
        copy.runtimeExtras[RenderExtrasKey.elementShader] = shader
        return copy
    }

    /// The `El.shader` attachment, if any.
    public var elementShader: ElementShader? {
        runtimeExtras[RenderExtrasKey.elementShader] as? ElementShader
    }
}

// MARK: - Per-frame draw record + uniform ABI

/// One `El.shader` pass emitted for a frame's instances (`ElementShaderDraw`): the layer marker it
/// shades, its spec, geometry and resolved uniforms.
public struct ElementShaderDraw: Sendable, Equatable {
    /// Index of the `KIND_LAYER` marker in the frame's instances.
    public var layerInstance: UInt32
    public var spec: ShaderSpec
    /// Element size in points (`u_rune.size`).
    public var logicalSize: SIMD2<Float>
    /// Element rect in device pixels `[x, y, w, h]`.
    public var elementRect: SIMD4<Float>
    /// Device pixels per point.
    public var scale: Float
    /// Runtime clock seconds when the shader opted in, else `0`.
    public var time: Float
    /// 16 x `float4` resolved uniform params.
    public var params: [SIMD4<Float>]
    public var paramCount: UInt32
    public private(set) var pending: ShaderPending
    public private(set) var textures: [ElementShaderTexture]
    /// Hash of everything above; changes whenever the pass's output can.
    public var stateHash: UInt64

    public init(
        layerInstance: UInt32,
        spec: ShaderSpec,
        logicalSize: SIMD2<Float>,
        elementRect: SIMD4<Float>,
        scale: Float,
        time: Float,
        params: [SIMD4<Float>],
        paramCount: UInt32,
        pending: ShaderPending = .unshaded,
        textures: [ElementShaderTexture] = []
    ) {
        self.layerInstance = layerInstance
        self.spec = spec
        self.logicalSize = logicalSize
        self.elementRect = elementRect
        self.scale = scale
        self.time = time
        var p = params
        if p.count < 16 { p += [SIMD4<Float>](repeating: .zero, count: 16 - p.count) }
        self.params = Array(p.prefix(16))
        self.paramCount = min(paramCount, UInt32(maxShaderUniformFloats))
        self.pending = pending
        self.textures = Self.fourTextures(textures)
        self.stateHash = Self.hashDrawState(
            specHash: spec.contentHash, logicalSize: logicalSize, elementRect: elementRect,
            scale: scale, time: time, params: self.params, paramCount: self.paramCount,
            pending: self.pending, textures: self.textures
        )
    }

    // Ordinary passes share one empty table. A value copy is created only
    // when a caller supplies auxiliary inputs.
    private static let emptyTextures = [ElementShaderTexture](repeating: .init(), count: maxShaderTextures)
    private static func fourTextures(_ inputs: [ElementShaderTexture]) -> [ElementShaderTexture] {
        if inputs.isEmpty { return emptyTextures }
        if inputs.count == maxShaderTextures { return inputs }
        var result = emptyTextures
        for (i, slot) in inputs.prefix(maxShaderTextures).enumerated() { result[i] = slot }
        return result
    }

    public func withTextures(_ inputs: [ElementShaderTexture]) -> Self {
        var copy = self
        copy.textures = Self.fourTextures(inputs)
        copy.refreshHash()
        return copy
    }

    public func withPending(_ mode: ShaderPending) -> Self {
        var copy = self
        copy.pending = mode
        copy.refreshHash()
        return copy
    }

    static func hashDrawState(
        specHash: UInt64, logicalSize: SIMD2<Float>, elementRect: SIMD4<Float>, scale: Float,
        time: Float, params: [SIMD4<Float>], paramCount: UInt32,
        pending: ShaderPending, textures: [ElementShaderTexture]
    ) -> UInt64 {
        var h: UInt64 = 0
        func mix(_ v: UInt64) {
            h = (((h << 5) | (h >> 59)) ^ v) &* 0x517c_c1b7_2722_0a95
        }
        func mixF(_ f: Float) { mix(UInt64(f.bitPattern)) }
        mix(specHash)
        mixF(logicalSize.x); mixF(logicalSize.y)
        for i in 0..<4 { mixF(elementRect[i]) }
        mixF(scale)
        mixF(time)
        mix(UInt64(paramCount))
        mix(UInt64(pending.rawValue))
        let active = (Int(min(paramCount, 64)) + 3) / 4
        for v in params.prefix(active) {
            for i in 0..<4 { mixF(v[i]) }
        }
        for slot in textures {
            mix(UInt64(slot.page ?? .max))
            if slot.page != nil {
                for i in 0..<4 { mixF(slot.atlasUV[i]) }
                for i in 0..<4 { mixF(slot.placeRect[i]) }
                mixF(slot.size.x)
                mixF(slot.size.y)
                mix(UInt64(slot.flags))
                mix(slot.contentTag.x)
                mix(slot.contentTag.y)
            }
        }
        return h
    }

    /// Keep the device-pixel offset and the cache key in sync when a
    /// capture or a child surface places this element at a new origin.
    public mutating func translate(dx: Float, dy: Float) {
        elementRect.x += dx
        elementRect.y += dy
        refreshHash()
    }

    private mutating func refreshHash() {
        stateHash = Self.hashDrawState(
            specHash: spec.contentHash, logicalSize: logicalSize, elementRect: elementRect,
            scale: scale, time: time, params: params, paramCount: paramCount,
            pending: pending, textures: textures
        )
    }

    /// A traversal may fold surrounding layer markers. Restrict fallback
    /// lookup to this subtree so identical child shaders never alias.
    mutating func translate(dx: Float, dy: Float, in instances: inout [RenderInstance],
                            subtree: Range<Int>, hint: Int) {
        let packed = packU64ToFloat4(stateHash)
        func matches(_ slot: Int) -> Bool {
            instances[slot].params.y == KIND_LAYER && instances[slot].params.w == layerShaderParam &&
                instances[slot].uv == packed
        }
        let slot = subtree.contains(hint) && matches(hint) ? hint : subtree.first(where: matches)
        translate(dx: dx, dy: dy)
        if let slot { instances[slot].uv = packU64ToFloat4(stateHash) }
    }

    /// Byte size of the uniform block (`size_of::<UniformBlock>() == 496`).
    public static let uniformBlockSize = 496

    /// The `RuneShaderUniforms` block as 124 little-endian 32-bit words (`uniform_block`):
    /// `size`@0, `pixel_size`@8, `layer_offset`@16, `layer_size`@24, `scale`@32, `time`@36,
    /// `param_count`@40, `srgb_blend`@44, `params`@48, `tex`@304.
    public func uniformBlock(layerRect: SIMD4<Float>, srgbBlend: Bool) -> [UInt32] {
        uniformBlockWithBound(layerRect: layerRect, srgbBlend: srgbBlend, boundMask: 0xf)
    }

    /// Zero the whole descriptor for each absent texture, even when its atlas
    /// entry exists but was evicted or still awaits upload on this device.
    public func uniformBlockWithBound(layerRect: SIMD4<Float>, srgbBlend: Bool, boundMask: UInt8) -> [UInt32] {
        var words = [UInt32](repeating: 0, count: Self.uniformBlockSize / 4)
        func put(_ i: Int, _ f: Float) { words[i] = f.bitPattern }
        put(0, logicalSize.x); put(1, logicalSize.y)
        put(2, max(elementRect.z, 1)); put(3, max(elementRect.w, 1))
        put(4, layerRect.x - elementRect.x); put(5, layerRect.y - elementRect.y)
        put(6, max(layerRect.z, 1)); put(7, max(layerRect.w, 1))
        put(8, scale)
        put(9, time)
        words[10] = paramCount
        words[11] = srgbBlend ? 1 : 0
        for (i, v) in params.prefix(16).enumerated() {
            for k in 0..<4 { put(12 + i * 4 + k, v[k]) }
        }
        for (i, slot) in textures.enumerated() where slot.page != nil && boundMask & (1 << i) != 0 {
            let base = 76 + i * 12
            for k in 0..<4 {
                put(base + k, slot.atlasUV[k])
                put(base + 4 + k, slot.placeRect[k])
            }
            put(base + 8, slot.size.x)
            put(base + 9, slot.size.y)
            words[base + 10] = slot.flags
        }
        return words
    }
}

extension RenderFrame {
    /// The `El.shader` draw matching the layer marker at `instance`, if any.
    public func elementShader(forLayerAt instance: Int) -> ElementShaderDraw? {
        elementShaders.first { $0.layerInstance == UInt32(instance) }
    }
}

extension ElementShaderDraw {
    /// Re-points each draw at its layer marker in the final instance list (paint may reorder or
    /// retain instances after emission); draws whose marker is gone are dropped.
    static func remap(_ draws: [ElementShaderDraw], to instances: [RenderInstance]) -> [ElementShaderDraw] {
        guard !draws.isEmpty else { return draws }
        var markers: [Int] = []
        for (i, inst) in instances.enumerated() where inst.params.y == KIND_LAYER && inst.params.w == layerShaderParam {
            markers.append(i)
        }
        var used = Set<Int>()
        var out: [ElementShaderDraw] = []
        out.reserveCapacity(draws.count)
        for var draw in draws {
            let packed = packU64ToFloat4(draw.stateHash)
            let hinted = Int(draw.layerInstance)
            let index: Int?
            if hinted < instances.count, instances[hinted].params.y == KIND_LAYER,
               instances[hinted].params.w == layerShaderParam, instances[hinted].uv == packed, !used.contains(hinted) {
                index = hinted
            } else {
                index = markers.first { !used.contains($0) && instances[$0].uv == packed }
            }
            guard let index else { continue }
            used.insert(index)
            draw.layerInstance = UInt32(index)
            out.append(draw)
        }
        return out
    }
}

extension Runtime {
    /// Custom element shaders emitted for the last painted frame (`Runtime::element_shaders`).
    public var elementShaders: [ElementShaderDraw] { paintElementShaders }

    /// Whether a visible clocked `El.shader` keeps the window animating (`shader_clocks_active`).
    public var shaderClocksActive: Bool { paintShaderClocksActive }
}

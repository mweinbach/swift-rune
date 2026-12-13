import RuneRef

extension RenderInstance {
    var needsExtendedPaint: Bool {
        if params.y == KIND_IMAGE { return params.z >= Float(IMAGE_FLAG_DISPLAY_P3) }
        return boxSlant != 0 || (params.y == KIND_DASHED && uv.w > 0.5)
    }
}

/// The normal compositor and its precompiled library remain usable without
/// compiling this shader. Only layers with a matrix, filter or extended blend state
/// instantiate an additional pipeline.
struct ProjectedLayerUniforms: Sendable {
    var source: SIMD4<Float>
    var sampleInfo: SIMD4<Float>
    var clip: SIMD4<Float>
    var fade: SIMD4<UInt32>
    var hole: SIMD4<Float>
    var forward0, forward1, forward2: SIMD4<Float>
    var inverse0, inverse1, inverse2: SIMD4<Float>

    init?(instance: RenderInstance, source: SIMD4<Float>, contentSize: SIMD2<Float>, hole: SIMD4<Float>) {
        guard source.z > 0, source.w > 0, contentSize.x > 0, contentSize.y > 0 else { return nil }
        self.source = source
        sampleInfo = SIMD4(contentSize.x, contentSize.y, instance.fill.w, instance.layerBlend == .plusLighter ? 1 : 0)
        self.clip = instance.clip
        self.fade = instance.fade
        self.hole = hole
        func row(_ m: [Double], _ i: Int) -> SIMD4<Float> {
            SIMD4(Float(m[i]), Float(m[i + 1]), Float(m[i + 2]), 0)
        }
        if let transform = instance.layerTransform {
            let matrix = transform.matrix
            guard let inverse = matrix.inverse, inverse.rows.allSatisfy({ Float($0).isFinite }) else { return nil }
            forward0 = row(matrix.rows, 0)
            forward1 = row(matrix.rows, 3)
            forward2 = row(matrix.rows, 6)
            inverse0 = row(inverse.rows, 0)
            // Only a hoisted presence transition opts into the interior
            // hardware-filter sample. Other affine layers use exact taps.
            if instance.isAffineLayer && instance.fill.x == 1 { inverse0.w = 1 }
            inverse1 = row(inverse.rows, 3)
            inverse2 = row(inverse.rows, 6)
        } else {
            forward0 = SIMD4(1, 0, 0, 0)
            forward1 = SIMD4(0, 1, 0, 0)
            forward2 = SIMD4(0, 0, 1, 0)
            inverse0 = forward0
            inverse1 = forward1
            inverse2 = forward2
        }
    }
}

extension RenderShaders {
    static let layerEffectsMSL = """
    #include <metal_stdlib>
    using namespace metal;

    \(clipMSL)

    struct Globals {
        float2 viewport;
        float2 pad;
        float4 flags;
        float4 projection;
    };
    struct Composite {
        float4 source;
        float4 sampleInfo;
        float4 clip;
        uint4 fade;
        float4 hole;
        float4 f0, f1, f2;
        float4 i0, i1, i2;
    };

    vertex float4 layer_effect_vs(uint index [[vertex_id]], constant Composite &u [[buffer(0)]],
                                  constant Globals &g [[buffer(1)]], constant float4* filters [[buffer(2)]]) {
        float2 c = float2(float(index & 1), float(index >> 1));
        float2 edge = u.source.zw / u.sampleInfo.xy;
        if (u.f0.w == 6.0) edge += filters[2].xy;
        float3 q = float3(u.source.xy - edge + c * (u.source.zw + 2.0 * edge), 1.0);
        float2 p = float2(dot(u.f0.xyz, q), dot(u.f1.xyz, q));
        float w = dot(u.f2.xyz, q);
        float2 size = g.projection.z > 0.0 ? g.projection.zw : g.viewport;
        float2 ndc = (p - w * g.projection.xy) / size * 2.0 - w;
        return float4(ndc.x, -ndc.y, 0.0, w);
    }

    inline float4 sample_layer(int2 p, constant Composite &u, texture2d<float> source) {
        int2 size = min(int2(u.sampleInfo.xy), int2(source.get_width(), source.get_height()));
        if (any(p < int2(0)) || any(p >= size)) return float4(0);
        float4 value = source.read(uint2(p));
        return u.sampleInfo.w > 0.0 ? clamp(value, float4(0), float4(1)) : value;
    }

    inline float2 mask_stop(constant float4* f, uint i) {
        float4 pair = f[2u + i / 2u];
        return (i & 1u) == 0u ? pair.xy : pair.zw;
    }

    inline float mask_alpha(constant float4* f, float2 pos) {
        uint count = uint(clamp(f[1].x, 0.0, 16.0));
        if (count == 0) return 1.0;
        float t = 0.5 + dot(pos - f[0].xy, f[0].zw);
        float2 prev = mask_stop(f, 0);
        if (t < prev.x) return prev.y;
        for (uint i = 1; i < count; ++i) {
            float2 next = mask_stop(f, i);
            if (t < next.x) {
                float span = next.x - prev.x;
                float k = span > 1e-6 ? clamp((t - prev.x) / span, 0.0, 1.0) : 0.0;
                return mix(prev.y, next.y, k);
            }
            prev = next;
        }
        return prev.y;
    }

    inline float4 bilinear_layer(float2 p, constant Composite &u, texture2d<float> source) {
        float2 uv = ((p - u.source.xy) / u.source.zw) * u.sampleInfo.xy - 0.5;
        if (any(uv <= float2(-1.0)) || any(uv >= u.sampleInfo.xy)) return float4(0.0);
        if (u.i0.w == 1.0 && u.sampleInfo.w == 0.0 &&
            all(uv >= float2(0.0)) && all(uv <= u.sampleInfo.xy - 1.0)) {
            constexpr sampler linearLayer(coord::normalized, filter::linear, address::clamp_to_edge);
            float2 size = float2(source.get_width(), source.get_height());
            return source.sample(linearLayer, (uv + 0.5) / size, level(0.0));
        }
        int2 t = int2(floor(uv));
        float2 f = fract(uv);
        float4 a = mix(sample_layer(t, u, source), sample_layer(t + int2(1, 0), u, source), f.x);
        float4 b = mix(sample_layer(t + int2(0, 1), u, source), sample_layer(t + int2(1, 1), u, source), f.x);
        return mix(a, b, f.y);
    }

    inline float4 motion_color(float2 p, constant Composite &u, constant float4* f, texture2d<float> source) {
        float2 d = p - f[0].xy;
        float2 v = f[0].zw + float2(dot(d, f[1].xy), dot(d, f[1].zw));
        float len = length(v);
        if (len > f[2].z) { v *= f[2].z / len; len = f[2].z; }
        if (len < 0.25) return bilinear_layer(p, u, source);
        uint count = clamp(uint(ceil(len)), 3u, 64u);
        float4 sum = float4(0.0);
        float weights = 0.0;
        for (uint i = 0; i < count; ++i) {
            float t = (float(i) + 0.5) / float(count) - 0.5;
            float w = f[2].w > 0.5 ? 0.5 * (1.0 + cos(6.28318530718 * t)) : 1.0;
            sum += bilinear_layer(p - v * t, u, source) * w;
            weights += w;
        }
        return sum / max(weights, 1e-4);
    }

    inline float4 scroll_sample(float2 p, constant Composite &u, constant float4* f, texture2d<float> source) {
        float2 low = max(f[0].xy, u.source.xy) + 0.5;
        float2 high = min(f[0].zw, u.source.xy + u.source.zw) - 0.5;
        if (f[7].x > 0.0) {
            float4 crop = u.f0.w < 0.0 ? f[6] : f[5];
            low = max(low, crop.xy + 0.5);
            high = min(high, crop.zw - 0.5);
        }
        return bilinear_layer(clamp(p, low, max(low, high)), u, source);
    }

    inline float4 scroll_gaussian(float2 p, constant Composite &u, constant float4* f, texture2d<float> source) {
        float4 inner = f[3];
        int edge = p.y < inner.y ? 1 : p.y >= inner.w ? 3 : p.x < inner.x ? 0 : p.x >= inner.z ? 2 : -1;
        if (f[7].x > 0.0) {
            float4 outputBounds = u.f0.w < 0.0 ? f[5] : f[4];
            if (any(p < outputBounds.xy) || any(p >= outputBounds.zw)) return float4(0.0);
            edge = clamp(int(f[7].x) - 1, 0, 3);
        }
        float4 sum = scroll_sample(p, u, f, source);
        if (edge < 0 || f[1][edge] <= 0.0) return sum;
        float distanceIn = (p[edge & 1] - f[0][edge]) * (edge < 2 ? 1.0 : -1.0);
        float d = clamp(1.0 - distanceIn / f[1][edge], 0.0, 1.0);
        float sigma = f[2][edge] * d * d;
        if (sigma <= 0.05) return sum;
        bool crossAxis = u.f0.w > 0.0;
        float2 axis = (((edge & 1) == 1) != crossAxis) ? float2(0.0, 1.0) : float2(1.0, 0.0);
        float radius = ceil(3.0 * sigma);
        float stridePx = max(1.0, radius / 96.0);
        float k = -0.5 / (sigma * sigma);
        float weights = 1.0;
        for (int i = 0; i < 48; ++i) {
            float a = float(i * 2 + 1) * stridePx;
            if (a > radius) break;
            float b = a + stridePx;
            float wa = exp(a * a * k);
            float wb = b <= radius ? exp(b * b * k) : 0.0;
            float w = wa + wb;
            float2 off = axis * (a + stridePx * (wb / max(w, 1e-8)));
            sum += w * (scroll_sample(p - off, u, f, source) + scroll_sample(p + off, u, f, source));
            weights += 2.0 * w;
        }
        return sum / weights;
    }

    fragment float4 layer_effect_fs(float4 position [[position]], constant Composite &u [[buffer(0)]],
                                    constant Globals &g [[buffer(1)]], constant float4* filters [[buffer(2)]],
                                    texture2d<float> source [[texture(1)]]) {
        float2 screen = position.xy + g.projection.xy;
        if (u.f0.w == -7.0) return scroll_gaussian(screen, u, filters, source);
        float coverage = clip_alpha_stops(screen, u.clip, u.fade, g.flags.zw) * u.sampleInfo.z;
        if (u.hole.w > 0.0) {
            float d = length(screen - u.hole.xy) - 0.5 * (u.hole.z + u.hole.w);
            coverage *= clamp(d / max(u.hole.w - u.hole.z, 1.0) + 0.5, 0.0, 1.0);
        }
        float3 q = float3(screen, 1.0);
        float w = dot(u.i2.xyz, q);
        if (!(w > 1e-6) || coverage <= 0.0) discard_fragment();
        float2 p = float2(dot(u.i0.xyz, q), dot(u.i1.xyz, q)) / w;
        if (u.f0.w == 4.0) coverage *= mask_alpha(filters, screen);
        if (u.f0.w == 6.0) return motion_color(p, u, filters, source) * coverage;
        if (u.f0.w == 7.0) return scroll_gaussian(p, u, filters, source) * coverage;
        float2 uv = ((p - u.source.xy) / u.source.zw) * u.sampleInfo.xy - 0.5;
        if (any(uv <= float2(-1.0)) || any(uv >= u.sampleInfo.xy)) discard_fragment();
        return bilinear_layer(p, u, source) * coverage;
    }
    """
    static let filteredBackdropMSL = backdropCompositeMSL + """

    fragment float4 filtered_backdrop_fs(BCompOut i [[stage_in]],
        texture2d<float> blurred [[texture(0)]], sampler smp [[sampler(0)]],
        constant BlurLevel &u [[buffer(0)]], constant RenderGlobals &g [[buffer(1)]],
        constant float4* matrix [[buffer(2)]]) {
        float2 screen = i.pos.xy + i.origin;
        float2 halfSize = i.rect.zw * 0.5;
        float d = sd_rounded(screen - (i.rect.xy + halfSize), halfSize, i.radii);
        float cov = clamp(0.5 - d, 0.0, 1.0) * clip_alpha_stops(screen, i.clip, i.fade, g.flags.zw) * i.alpha;
        float4 color = blurred.sample(smp, (screen - u.place.xy) / u.place.zw, level(0.0));
        float4 straight = float4(0.0);
        if (color.a > 1e-6) {
            straight = float4(color.rgb / color.a, clamp(color.a, 0.0, 1.0));
            if (g.flags.x == 0.0) {
                float3 v = abs(straight.rgb);
                float3 encoded = 1.055 * pow(max(v, float3(1e-6)), float3(1.0 / 2.4)) - 0.055;
                straight.rgb = sign(straight.rgb) * select(encoded, 12.92 * v, v <= 0.0031308);
            }
        }
        float4 c = clamp(float4(dot(matrix[0], straight), dot(matrix[1], straight),
                                dot(matrix[2], straight), dot(matrix[3], straight)) + matrix[4], 0.0, 1.0);
        if (g.flags.x == 0.0) {
            float3 decoded = pow((c.rgb + 0.055) / 1.055, float3(2.4));
            c.rgb = select(decoded, c.rgb / 12.92, c.rgb <= 0.04045);
        }
        return float4(c.rgb * c.a, c.a) * cov;
    }
    """

}

#if canImport(Metal) && canImport(QuartzCore)
@preconcurrency import Metal

extension ProjectedLayerUniforms {
    private static let emptyFilters = [SIMD4<Float>](repeating: .zero, count: 10)

    mutating func bind(_ encoder: MTLRenderCommandEncoder, tag: Float = 0, data: [SIMD4<Float>]? = nil) {
        forward0.w = data == nil ? 0 : tag
        encoder.setVertexBytes(&self, length: MemoryLayout<Self>.stride, index: 0)
        encoder.setFragmentBytes(&self, length: MemoryLayout<Self>.stride, index: 0)
        (data ?? Self.emptyFilters).withUnsafeBytes { bytes in
            encoder.setVertexBytes(bytes.baseAddress!, length: bytes.count, index: 2)
            encoder.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 2)
        }
    }
}

extension RenderFrameEngine {
    struct ExtendedPaintKey: Hashable {
        let format: MTLPixelFormat
        let additive: Bool
        let springs: Bool
    }

    func extendedPaintPipeline(format: MTLPixelFormat, additive: Bool, springs: Bool) throws -> MTLRenderPipelineState {
        let key = ExtendedPaintKey(format: format, additive: additive, springs: springs)
        if let cached = extendedPaintPipelines[key] { return cached }
        let vertex = springs ? uberVertSprings : uberVert
        let pipeline = try ShaderLibraryCache.makeState(
            named: "extended_paint", source: RenderShaders.extendedPaintMSL, requiredFunction: "fs",
            on: device, variant: [AnyHashable(key), AnyHashable(ObjectIdentifier(vertex))]
        ) { library, _ in
            guard let fragment = library.makeFunction(name: "fs") else {
                throw MetalRenderer.RendererError.shaderCompileFailed("Missing extended paint fragment")
            }
            return try Self.makePipeline(device: device, vert: vertex, frag: fragment, format: format, additive: additive)
        }
        extendedPaintPipelines[key] = pipeline
        return pipeline
    }

    func scrollFadeFirstPass(commandBuffer: MTLCommandBuffer, source: MTLTexture,
                             marker: RenderInstance, rect: SIMD4<Float>, data: [SIMD4<Float>],
                             globals: RenderGlobals) throws -> MTLTexture {
        let pipeline = try layerEffectPipeline(format: source.pixelFormat, mode: .normal)
        let size = SIMD2(rect.z, rect.w)
        guard var uniforms = ProjectedLayerUniforms(instance: marker, source: rect, contentSize: size, hole: .zero),
              let temp = layersPool.acquireTarget(device: device, width: Int(size.x), height: Int(size.y),
                                                   format: source.pixelFormat, label: "rune.scroll.blur") else {
            throw MetalRenderer.RendererError.textureAllocationFailed(resource: "scroll blur",
                                                                      width: Int(size.x), height: Int(size.y))
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = temp
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            layersPool.recycleTarget(temp)
            throw MetalRenderer.RendererError.shaderCompileFailed("Could not encode the first scroll blur pass")
        }
        frameDraws.addPass()
        var g = globals
        g.projection = SIMD4(rect.x, rect.y, Float(temp.width), Float(temp.height))
        enc.setRenderPipelineState(pipeline)
        uniforms.bind(enc, tag: -layerScrollFadeBlurParam, data: data)
        enc.setVertexBytes(&g, length: MemoryLayout<RenderGlobals>.stride, index: 1)
        enc.setFragmentBytes(&g, length: MemoryLayout<RenderGlobals>.stride, index: 1)
        enc.setFragmentTexture(source, index: 1)
        frameDraws.addDraws()
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
        layersPool.recordExtraPass()
        return temp
    }

    struct LayerPipelineKey: Hashable {
        let format: MTLPixelFormat
        let mode: BlendMode
        let backdrop: Bool
    }

    func layerEffectPipeline(format: MTLPixelFormat, mode: BlendMode, backdrop: Bool = false) throws -> MTLRenderPipelineState {
        let key = LayerPipelineKey(format: format, mode: mode, backdrop: backdrop)
        if let pipeline = layerEffectPipelines[key] { return pipeline }
        let fs = backdrop ? "filtered_backdrop_fs" : "layer_effect_fs"
        let vs = backdrop ? "backdrop_composite_vs" : "layer_effect_vs"
        let pipeline = try ShaderLibraryCache.makeState(
            named: backdrop ? "filtered_backdrop" : "layer_effects",
            source: backdrop ? RenderShaders.filteredBackdropMSL : RenderShaders.layerEffectsMSL,
            requiredFunction: fs, on: device, variant: key
        ) { library, _ in
            guard let vertex = library.makeFunction(name: vs),
                  let fragment = library.makeFunction(name: fs) else {
                throw MetalRenderer.RendererError.shaderCompileFailed("Missing layer effects entry points")
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            let a = descriptor.colorAttachments[0]!
            a.pixelFormat = format
            blendModeState(mode).apply(to: a)
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        layerEffectPipelines[key] = pipeline
        return pipeline
    }
}
#endif

/// Metal's external texture ABI. The argument names in a stage are derived
/// from the layout to avoid collisions when a pipeline has multiple groups.
public enum MetalExternalTextureShader {
    public static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct RuneExternalParams {
        float4x4 yuv;
        float3x3 gamut;
        float4 src;
        float4 dst;
        float3x2 sampleTransform;
        float3x2 loadTransform;
        uint2 size;
        uint numPlanes;
        uint pad;
    };
    static_assert(sizeof(RuneExternalParams) == 208, "external texture parameter layout");

    inline uint2 rune_external_dimensions(texture2d<float> y, constant RuneExternalParams& p) {
        return all(p.size > uint2(0)) ? p.size : uint2(y.get_width(), y.get_height());
    }

    inline float3 rune_external_decode(float3 v, float4 f) {
        float3 high = pow(max((v + f.x - 1.0f) / f.x, 0.0f), float3(f.z));
        return select(high, v / f.w, v < f.w * f.y);
    }

    inline float3 rune_external_encode(float3 v, float4 f) {
        float3 high = f.x * pow(max(v, 0.0f), float3(1.0f / f.z)) - (f.x - 1.0f);
        return select(high, v * f.w, v < f.y);
    }

    inline float4 rune_external_convert(float4 rgba, float2 cbcr, float cr,
                                        constant RuneExternalParams& p) {
        if (p.numPlanes == 1u) return rgba;
        float4 yuv = float4(rgba.r, cbcr.r, p.numPlanes == 2u ? cbcr.g : cr, 1.0f);
        float3 linear = rune_external_decode((p.yuv * yuv).rgb, p.src);
        return float4(rune_external_encode(p.gamut * linear, p.dst), 1.0f);
    }

    inline float2 rune_external_uv(texture2d<float> plane, float2 uv) {
        float2 inset = 0.5f / float2(plane.get_width(), plane.get_height());
        return clamp(uv, inset, 1.0f - inset);
    }

    inline float4 rune_external_sample(texture2d<float> y, texture2d<float> uv, texture2d<float> v,
                                       constant RuneExternalParams& p, sampler smp, float2 coords) {
        float2 xy = p.sampleTransform * float3(coords, 1.0f);
        float4 first = y.sample(smp, rune_external_uv(y, xy), level(0.0f));
        if (p.numPlanes == 1u) return first;
        float2 pair = uv.sample(smp, rune_external_uv(uv, xy), level(0.0f)).rg;
        float cr = p.numPlanes == 3u ? v.sample(smp, rune_external_uv(v, xy), level(0.0f)).r : 0.0f;
        return rune_external_convert(first, pair, cr, p);
    }

    inline uint2 rune_external_chroma_coord(texture2d<float> plane, float2 normalized) {
        uint2 size = uint2(plane.get_width(), plane.get_height());
        return min(uint2(normalized * float2(size)), size - 1u);
    }

    inline float4 rune_external_load(texture2d<float> y, texture2d<float> uv, texture2d<float> v,
                                     constant RuneExternalParams& p, uint2 coords) {
        if (any(coords >= rune_external_dimensions(y, p))) return float4(0.0f);
        float2 xy = p.loadTransform * float3(float2(coords), 1.0f);
        float2 size = float2(y.get_width(), y.get_height());
        if (any(xy < 0.0f) || any(xy >= size)) return float4(0.0f);
        float4 first = y.read(uint2(xy));
        if (p.numPlanes == 1u) return first;
        float2 normalized = (floor(xy) + 0.5f) / size;
        float2 pair = uv.read(rune_external_chroma_coord(uv, normalized)).rg;
        float cr = p.numPlanes == 3u ? v.read(rune_external_chroma_coord(v, normalized)).r : 0.0f;
        return rune_external_convert(first, pair, cr, p);
    }
    """

    public struct Arguments: Sendable, Equatable {
        public let declaration: String
        public let values: String
        public let dimensions: String
    }
}

public extension MetalBindingLayout.Stage {
    /// Produces a parameter list and the corresponding expressions accepted
    /// by rune_external_sample, rune_external_load and the dimension helper.
    func externalArguments(group: UInt32, binding: UInt32) throws -> MetalExternalTextureShader.Arguments {
        guard case let .externalTexture(planes, parameters)? = target(group: group, binding: binding) else {
            throw GpuValidationError("Missing external texture at group \(group), binding \(binding)")
        }
        let prefix = "rune_external_\(group)_\(binding)"
        let names = (0..<3).map { "\(prefix)_\($0)" }
        let params = "\(prefix)_params"
        var arguments = (0..<3).map { "texture2d<float> \(names[$0]) [[texture(\(planes[$0]))]]" }
        arguments.append("constant RuneExternalParams& \(params) [[buffer(\(parameters))]]")
        return .init(declaration: arguments.joined(separator: ", "),
                     values: (names + [params]).joined(separator: ", "),
                     dimensions: "rune_external_dimensions(\(names[0]), \(params))")
    }
}

/// Compiled only for an alpha-cast shadow. The source capture stays sharp.
/// The padded R8 mask can therefore be reused after a pan or a color edit.
extension RenderShaders {
    static let dropShadowMSL = """
    #include <metal_stdlib>
    using namespace metal;

    \(clipMSL)

    struct AlphaFilter {
        float4 config, mapping, srcInfo;
        float4 taps[128];
    };

    struct Cast {
        float4 reach, originMeta;
        float4 blurMap[4], blurSize[4], geometry[16], color[16];
    };

    struct Placement {
        float4 source, target, clip;
        uint4 fade;
        float4 hole, stops;
    };

    vertex float4 shadow_alpha_vs(uint v [[vertex_id]]) {
        return float4(float((v << 1) & 2) * 2.0 - 1.0, float(v & 2) * 2.0 - 1.0, 0, 1);
    }

    inline float4 filtered_zero(texture2d<float> t, float2 q, float2 span) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 edge = saturate(q + 0.5) * saturate(span + 0.5 - q);
        if (any(edge <= 0.0)) return float4(0);
        float2 size = float2(t.get_width(), t.get_height());
        float2 uv = clamp(q, float2(0.5), max(span - 0.5, float2(0.5))) / size;
        return t.sample(s, uv, level(0.0)) * (edge.x * edge.y);
    }

    inline float4 sharp_texel(texture2d<float> t, int2 p, float2 span, bool additive) {
        if (any(p < int2(0)) || any(p >= int2(span))) return float4(0);
        float4 c = t.read(uint2(p));
        return additive ? saturate(c) : c;
    }

    inline float sharp_alpha(texture2d<float> t, float2 q, float2 span, bool additive) {
        if (!additive) return filtered_zero(t, q, span).a;
        if (any(q <= -0.5) || any(q >= span + 0.5)) return 0.0;
        // Additive captures must clamp before interpolation.
        float2 local = q - 0.5;
        int2 base = int2(floor(local));
        float2 f = fract(local);
        return mix(mix(sharp_texel(t, base, span, true).a,
                       sharp_texel(t, base + int2(1, 0), span, true).a, f.x),
                   mix(sharp_texel(t, base + int2(0, 1), span, true).a,
                       sharp_texel(t, base + int2(1, 1), span, true).a, f.x), f.y);
    }

    fragment float4 shadow_alpha_fs(float4 position [[position]], constant AlphaFilter &u [[buffer(0)]],
                                    texture2d<float> source [[texture(0)]]) {
        uint mode = uint(u.config.z);
        bool additive = u.mapping.w > 0.5;
        if (mode == 2) {
            float2 lo = (position.xy - 0.5) * u.mapping.xy - u.mapping.z + u.srcInfo.xy;
            float2 hi = (position.xy + 0.5) * u.mapping.xy - u.mapping.z + u.srcInfo.xy;
            int2 start = max(int2(0), int2(floor(lo)));
            int2 end = min(int2(u.srcInfo.zw), int2(ceil(hi)));
            float sum = 0;
            for (int y = start.y; y < end.y; ++y) {
                float wy = max(0.0, min(hi.y, float(y + 1)) - max(lo.y, float(y)));
                for (int x = start.x; x < end.x; ++x) {
                    float wx = max(0.0, min(hi.x, float(x + 1)) - max(lo.x, float(x)));
                    float a = source.read(uint2(x, y)).a;
                    sum += (additive ? saturate(a) : a) * wx * wy;
                }
            }
            return float4(sum / (u.mapping.x * u.mapping.y), 0, 0, 1);
        }
        uint taps = min(uint(u.config.w), 128u);
        float sum;
        if (mode == 3) {
            float2 p = position.xy - u.mapping.z + u.srcInfo.xy;
            sum = sharp_alpha(source, p, u.srcInfo.zw, additive) * u.taps[0].y;
            for (uint i = 1; i < taps; ++i) {
                float2 d = float2(u.taps[i].x, 0);
                sum += (sharp_alpha(source, p + d, u.srcInfo.zw, additive) +
                        sharp_alpha(source, p - d, u.srcInfo.zw, additive)) * u.taps[i].y;
            }
        } else {
            float2 axis = mode == 1 ? float2(0, 1) : float2(1, 0);
            float2 p = position.xy;
            sum = filtered_zero(source, p, u.config.xy).r * u.taps[0].y;
            for (uint i = 1; i < taps; ++i) {
                float2 d = axis * u.taps[i].x;
                sum += (filtered_zero(source, p + d, u.config.xy).r +
                        filtered_zero(source, p - d, u.config.xy).r) * u.taps[i].y;
            }
        }
        return float4(sum, 0, 0, 1);
    }

    vertex float4 shadow_compose_vs(uint v [[vertex_id]], constant Placement &p [[buffer(0)]],
                                    constant Cast &u [[buffer(1)]]) {
        float2 edge = float2(float(v & 1), float(v >> 1));
        float2 screen = p.source.xy - u.reach.xy + edge * (p.source.zw + u.reach.xy + u.reach.zw);
        float2 ndc = (screen - p.target.xy) / p.target.zw * 2.0 - 1.0;
        return float4(ndc.x, -ndc.y, 0, 1);
    }

    fragment float4 shadow_compose_fs(float4 pos [[position]], constant Placement &p [[buffer(0)]],
        constant Cast &u [[buffer(1)]], texture2d<float> sharp [[texture(0)]],
        texture2d<float> mask0 [[texture(1)]], texture2d<float> mask1 [[texture(2)]],
        texture2d<float> mask2 [[texture(3)]], texture2d<float> mask3 [[texture(4)]]) {
        float2 screen = pos.xy + p.target.xy;
        uint mode = uint(u.originMeta.w);
        bool additive = p.stops.w > 0.5;
        float coverage = 1;
        if (mode != 1) {
            coverage = clip_alpha_stops(screen, p.clip, p.fade, p.stops.xy) * saturate(p.stops.z);
            if (p.hole.w > 0.0) {
                float d = length(screen - p.hole.xy) - 0.5 * (p.hole.z + p.hole.w);
                coverage *= saturate(d / max(p.hole.w - p.hole.z, 1.0) + 0.5);
            }
            if (coverage <= 0.0) discard_fragment();
        }
        float4 stack = float4(0);
        if (mode == 2) {
            stack = filtered_zero(mask0, screen - u.blurMap[0].xy, u.blurSize[0].xy);
        } else {
            uint count = min(uint(u.originMeta.z), 16u);
            for (uint i = 0; i < count; ++i) {
                float4 geo = u.geometry[i];
                float alpha;
                if (geo.z < -0.5) {
                    alpha = sharp_alpha(sharp, screen - p.source.xy - geo.xy, p.source.zw, additive);
                } else {
                    uint slot = min(uint(geo.z), 3u);
                    float4 map = u.blurMap[slot];
                    float2 q = (screen - u.originMeta.xy - geo.xy + map.x) * map.yz;
                    float2 size = u.blurSize[slot].xy;
                    if (slot == 0) alpha = filtered_zero(mask0, q, size).r;
                    else if (slot == 1) alpha = filtered_zero(mask1, q, size).r;
                    else if (slot == 2) alpha = filtered_zero(mask2, q, size).r;
                    else alpha = filtered_zero(mask3, q, size).r;
                }
                float4 sh = u.color[i] * alpha;
                stack = sh + stack * (1.0 - sh.a);
            }
        }
        if (mode == 1) return stack;
        float4 source = sharp_texel(sharp, int2(floor(screen - p.source.xy)), p.source.zw, additive);
        return (source + stack * (1.0 - source.a)) * coverage;
    }
    """
}

extension RenderShaders {
    /// The atlas uses Rune's wide record for every quad. A filter reads only
    /// its source tile. A composite also applies the caller's clip and opacity.
    static let blurAtlasMSL = """
    #include <metal_stdlib>
    using namespace metal;

    \(clipMSL)

    struct Quad {
        float4 rect, source, fill, border, params, uv, clip;
        uint4 fade;
    };
    struct Globals {
        float4 projection;
        float2 stops;
        uint mode;
        uint reserved;
    };
    struct Raster {
        float4 position [[position]];
        uint instance [[flat]];
    };

    vertex Raster atlas_vs(uint id [[vertex_id]], uint instance [[instance_id]],
                           device const Quad *quads [[buffer(0)]],
                           constant Globals &g [[buffer(1)]]) {
        float4 r = quads[instance].rect;
        float2 p = r.xy + float2(float(id & 1u), float(id >> 1u)) * r.zw;
        float2 uv = (p - g.projection.xy) / g.projection.zw;
        return {float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), instance};
    }

    static inline float4 tileSample(texture2d<float> page, float2 p, float4 src) {
        constexpr sampler s(coord::pixel, address::clamp_to_edge, filter::linear);
        float2 edge = saturate(p + 0.5f) * saturate(src.zw + 0.5f - p);
        float2 texel = src.xy + clamp(p, float2(0.5f), src.zw - 0.5f);
        return page.sample(s, texel, level(0)) * (edge.x * edge.y);
    }

    static inline float4 row(texture2d<float> page, float2 p, Quad q) {
        float4 c = tileSample(page, p, q.uv) * q.params.z;
        float2 a = float2(q.border.x, 0);
        c += (tileSample(page, p + a, q.uv) + tileSample(page, p - a, q.uv)) * q.border.y;
        if (q.border.w > 0) {
            float2 b = float2(q.border.z, 0);
            c += (tileSample(page, p + b, q.uv) + tileSample(page, p - b, q.uv)) * q.border.w;
        }
        return c;
    }

    fragment float4 atlas_composite(Raster i [[stage_in]], texture2d<float> page [[texture(0)]],
                                    device const Quad *quads [[buffer(0)]],
                                    constant Globals &g [[buffer(1)]]) {
        Quad q = quads[i.instance];
        float2 screen = i.position.xy + g.projection.xy;
        float2 p = screen - q.rect.xy;
        float4 c;
        if (q.params.z > 0) {
            c = row(page, p, q) * q.params.z;
            float2 a = float2(0, q.border.x);
            c += (row(page, p + a, q) + row(page, p - a, q)) * q.border.y;
            if (q.border.w > 0) {
                float2 b = float2(0, q.border.z);
                c += (row(page, p + b, q) + row(page, p - b, q)) * q.border.w;
            }
        } else {
            c = page.read(uint2(q.uv.xy + floor(p)));
        }
        float mask = clip_alpha_stops(screen, q.clip, q.fade, g.stops);
        if (q.source.w > 0) {
            float mid = (q.source.z + q.source.w) * 0.5f;
            mask *= saturate((length(screen - q.source.xy) - mid) / max(q.source.w - q.source.z, 1.0f) + 0.5f);
        }
        return c * (q.fill.w * mask);
    }

    fragment float4 atlas_filter(Raster i [[stage_in]], texture2d<float> page [[texture(0)]],
                                 device const Quad *quads [[buffer(0)]],
                                 constant Globals &g [[buffer(1)]]) {
        Quad q = quads[i.instance];
        float2 p = i.position.xy - q.rect.xy;
        float2 scale = q.source.zw / q.rect.zw;
        if (g.mode == 2) {
            float2 lo = (p - 0.5f) * scale, hi = (p + 0.5f) * scale;
            uint2 end = min(uint2(q.source.zw), uint2(ceil(hi)));
            float4 accum = 0;
            for (uint y = uint(lo.y); y < end.y; ++y) {
                float h = min(hi.y, float(y + 1)) - max(lo.y, float(y));
                for (uint x = uint(lo.x); x < end.x; ++x) {
                    float w = min(hi.x, float(x + 1)) - max(lo.x, float(x));
                    accum += page.read(uint2(q.source.xy) + uint2(x, y)) * (w * h);
                }
            }
            return accum / (scale.x * scale.y);
        }
        if (g.mode == 3) return tileSample(page, p * scale, q.source);
        float2 axis = g.mode == 0 ? float2(1, 0) : float2(0, 1);
        float4 c = tileSample(page, p, q.source);
        if (q.params.w < 0) {
            c *= q.fill.y;
            int radius = min(48, int(q.fill.z + 0.5f));
            for (int j = 1; j <= radius; j += 2) {
                float x = float(j);
                float a = exp(x * x * q.fill.x);
                float b = j < radius ? exp((x + 1) * (x + 1) * q.fill.x) : 0;
                if (a + b > 0) {
                    float2 d = axis * (x + b / (a + b));
                    c += (tileSample(page, p + d, q.source) + tileSample(page, p - d, q.source)) * ((a + b) * q.fill.y);
                }
            }
            return c;
        }
        c *= q.fill.x;
        float2 taps[5] = {q.fill.yz, float2(q.fill.w, q.border.x), q.border.yz,
                          float2(q.border.w, q.params.x), q.params.yz};
        for (uint j = 0; j < min(5u, uint(q.params.w)); ++j) {
            float2 d = axis * taps[j].x;
            c += (tileSample(page, p + d, q.source) + tileSample(page, p - d, q.source)) * taps[j].y;
        }
        return c;
    }
    """
}

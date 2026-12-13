import Foundation

/// Faithful WGSL-to-MSL translations of upstream Rune shaders (`clip.wgsl`, `shader.wgsl`,
/// `gpu/springs.wgsl`, `backdrop_blur.wgsl`, `backdrop_composite.wgsl`, `layer_blur.wgsl`, `outline.wgsl`).
public enum RenderShaders {
    /// Upstream `clip.wgsl` WGSL source string (for compositors inspecting `CLIP_WGSL`).
    public static let clipWGSL: String = #"""
// Shared clip maths: the uber shader and compositor shaders (`rune::render::CLIP_WGSL`) use these.
// `clip_alpha(p, clip, fade)` takes a window device-pixel position, an instance's `clip` and its
// `fade` words (`vec4<u32>`), and returns the coverage of its rectangular, soft-edged and rounded
// (circular or continuous) clip.

// Apple's continuous corner of radius r: its curve leaves each edge K·r from the corner, and
// from the point (K·r, K·r) inside the corner it lies K·r·g(u) away, u running -1..1 across
// the quarter turn (0 on the diagonal; within 0.32% of r). Each quadrant takes its own
// corner's whole curve, as Core Animation does when K·r passes half the shorter side.
const CONTINUOUS_K: f32 = 1.52866483;
fn sd_continuous(p: vec2<f32>, half: vec2<f32>, r: f32) -> f32 {
    let e = CONTINUOUS_K * r;
    let q = half - abs(p);
    let v = vec2<f32>(e) - q;
    if (v.x <= 0.0 || v.y <= 0.0) { return max(-q.x, -q.y); }
    let u = atan2(v.y, v.x) * (4.0 / 3.14159265) - 1.0;
    let u2 = u * u;
    return length(v) - e * (1.14602295 + u2 * (-0.37573161 + u2 * (0.30796609 - 0.07724354 * u2)));
}

fn sd_rounded(p: vec2<f32>, half: vec2<f32>, radii: vec4<f32>) -> f32 {
    // radii: top-left, top-right, bottom-right, bottom-left (y down). Negative is continuous.
    var r = radii.x;
    if (p.x > 0.0) {
        r = select(radii.y, radii.z, p.y > 0.0);
    } else {
        r = select(radii.x, radii.w, p.y > 0.0);
    }
    if (r < 0.0) { return sd_continuous(p, half, min(-r, min(half.x, half.y))); }
    r = min(r, min(half.x, half.y));
    let q = abs(p) - half + vec2<f32>(r);
    return min(max(q.x, q.y), 0.0) + length(max(q, vec2<f32>(0.0))) - r;
}

// Signed distance to a slanted rounded box inscribed inside `[-half, half]`: `slant` is
// `tan(radians)` (positive leans the top edge right), clamped to `half.x / half.y` so narrow
// boxes stay inside their rect. Scaling `x` by `cos(theta) = inverseSqrt(1 + t * t)` gives true
// Euclidean distance on all four edges (uniform border width and 1 px anti-aliasing).
fn sd_slanted(p: vec2<f32>, half: vec2<f32>, radii: vec4<f32>, slant: f32) -> f32 {
    if (slant == 0.0 || half.y <= 0.0) {
        return sd_rounded(p, half, radii);
    }
    let max_t = half.x / half.y;
    let t = clamp(slant, -max_t, max_t);
    let hx = max(half.x - abs(t) * half.y, 0.0);
    let c = inverseSqrt(1.0 + t * t);
    return sd_rounded(vec2<f32>((p.x + t * p.y) * c, p.y), vec2<f32>(hx * c, half.y), radii);
}

// A soft edge's coverage `d` in from it: smoothstep over `fade`, linear over `-fade` when it's
// negative (`El::clip_fade_linear`), and a hard, anti-aliased edge at zero.
fn ramp(d: f32, fade: f32) -> f32 {
    if (fade == 0.0) {
        return clamp(d + 0.5, 0.0, 1.0);
    }
    let x = clamp(d / abs(fade), 0.0, 1.0);
    if (fade < 0.0) {
        return x;
    }
    return x * x * (3.0 - 2.0 * x);
}

// Piecewise-linear soft edge through up to three interior `(t, alpha)` stops already unpacked
// into `ts` and `ys`, anchored at `(0, 0)` and `(1, 1)` (`ScrollFade::stops`).
fn ramp_stops(d: f32, fade: f32, ts: vec4<f32>, ys: vec4<f32>) -> f32 {
    if (fade == 0.0) {
        return clamp(d + 0.5, 0.0, 1.0);
    }
    let w = abs(fade);
    if (d >= w) {
        return 1.0;
    }
    if (d <= 0.0) {
        return 0.0;
    }
    let x = d / w;
    var px = 0.0;
    var py = 0.0;
    for (var k = 0u; k < 4u; k++) {
        let nx = ts[k];
        let ny = ys[k];
        if (x <= nx) {
            let span = nx - px;
            if (span > 1e-6) {
                return mix(py, ny, (x - px) / span);
            }
            return ny;
        }
        px = nx;
        py = ny;
    }
    return 1.0;
}

fn unpack_clip_radii(w: u32) -> vec4<f32> {
    if (w == 0u) { return vec4<f32>(0.0); }
    if ((w & 0x60000000u) != 0x60000000u) {
        return vec4<f32>(bitcast<f32>(w));
    }
    let step = select(0.5, 2.0, (w & 0x10000000u) != 0u);
    let sgn = select(1.0, -1.0, (w & 0x80000000u) != 0u);
    return vec4<f32>(
        f32(w & 0x7fu),
        f32((w >> 7u) & 0x7fu),
        f32((w >> 14u) & 0x7fu),
        f32((w >> 21u) & 0x7fu),
    ) * (step * sgn);
}

// Unpacks two IEEE-754 binary16 half floats (low in bits 0..16, high in 16..32) using only
// core u32/f32 ops, so shaders validate without Naga's `SHADER_FLOAT16_IN_FLOAT32` capability.
// Each half is decoded with scalar selects: a vector select of integers becomes GLSL's
// `mix(uvec2, uvec2, bvec2)`, which GLSL ES 3.00 (WebGL2) doesn't have.
fn unpack_f16(h: u32) -> f32 {
    let sign = (h & 0x8000u) << 16u;
    let exp = (h >> 10u) & 0x1Fu;
    let mant = h & 0x03FFu;
    let sub = sign | bitcast<u32>(f32(mant) * (1.0 / 16777216.0));
    let norm = sign | ((exp + 112u) << 23u) | (mant << 13u);
    let inf_nan = sign | 0x7F800000u | (mant << 13u) | select(0u, 0x00400000u, mant != 0u);
    return bitcast<f32>(select(select(norm, inf_nan, exp == 31u), sub, exp == 0u));
}
fn unpack_f16x2(packed: u32) -> vec2<f32> {
    return vec2<f32>(unpack_f16(packed & 0xFFFFu), unpack_f16(packed >> 16u));
}

fn clip_alpha_stops(p: vec2<f32>, c: vec4<f32>, packed: vec4<u32>, stops: vec2<f32>) -> f32 {
    if (!(c.z > c.x && c.w > c.y)) {
        return 0.0;
    }
    var f = vec4<f32>(0.0);
    if ((packed.x | packed.y) != 0u) {
        f = vec4<f32>(unpack_f16x2(packed.x), unpack_f16x2(packed.y));
    }
    let hard = vec4<f32>(p - c.xy, c.zw - p);
    var alpha = 1.0;
    // `packed.z` is `@interpolate(flat)`, so these branches are uniform across every pixel of an
    // instance: instances without stop-tagged edges never unpack `stops` or run `ramp_stops`.
    if (packed.z == 0u) {
        alpha = ramp(hard.x, f.x) * ramp(hard.y, f.y) * ramp(hard.z, f.z) * ramp(hard.w, f.w);
    } else if ((packed.z & 0x80808080u) == 0u) {
        for (var edge = 0u; edge < 4u; edge++) {
            let off_u = (packed.z >> (edge * 8u)) & 0x7Fu;
            var a: f32;
            if (off_u >= 127u) {
                a = ramp(hard[edge], 0.0);
            } else if (off_u > 0u) {
                let offset = f32(off_u) * (1.0 / 127.0);
                a = min(ramp(hard[edge], 0.0), ramp(hard[edge] + offset * abs(f[edge]), f[edge]));
            } else {
                a = ramp(hard[edge], f[edge]);
            }
            alpha *= a;
        }
    } else {
        // Unpack the three interior `(t, alpha)` stops once outside the edge loop (`1/200` quantization).
        let lo = u32(stops.x + 0.5);
        let hi = u32(stops.y + 0.5);
        let ts = vec4<f32>(
            f32(lo & 0xFFu),
            f32((lo >> 16u) & 0xFFu),
            f32((hi >> 8u) & 0xFFu),
            200.0,
        ) * (1.0 / 200.0);
        let ys = vec4<f32>(
            f32((lo >> 8u) & 0xFFu),
            f32(hi & 0xFFu),
            f32((hi >> 16u) & 0xFFu),
            200.0,
        ) * (1.0 / 200.0);
        for (var edge = 0u; edge < 4u; edge++) {
            let raw_off = (packed.z >> (edge * 8u)) & 0xFFu;
            let is_stops = (raw_off & 0x80u) != 0u;
            let off_u = raw_off & 0x7Fu;
            // Keep the original sub-pixel ramp exactly when its origin is the hard edge.
            var a: f32;
            if (off_u >= 127u) {
                a = ramp(hard[edge], 0.0);
            } else if (off_u > 0u) {
                let shifted = hard[edge] + (f32(off_u) * (1.0 / 127.0)) * abs(f[edge]);
                var r: f32;
                if (is_stops) {
                    r = ramp_stops(shifted, f[edge], ts, ys);
                } else {
                    r = ramp(shifted, f[edge]);
                }
                a = min(ramp(hard[edge], 0.0), r);
            } else if (is_stops) {
                a = ramp_stops(hard[edge], f[edge], ts, ys);
            } else {
                a = ramp(hard[edge], f[edge]);
            }
            alpha *= a;
        }
    }
    if packed.w != 0u {
        let half = (c.zw - c.xy) * 0.5;
        alpha *= clamp(0.5 - sd_rounded(p - c.xy - half, half, unpack_clip_radii(packed.w)), 0.0, 1.0);
    }
    return alpha;
}

fn clip_alpha(p: vec2<f32>, c: vec4<f32>, packed: vec4<u32>) -> f32 {
    return clip_alpha_stops(p, c, packed, vec2<f32>(0.0));
}

fn srgb_encode(x: vec3<f32>) -> vec3<f32> {
    let v = clamp(x, vec3<f32>(0.0), vec3<f32>(1.0));
    return select(1.055 * pow(v, vec3<f32>(1.0 / 2.4)) - 0.055, v * 12.92, v <= vec3<f32>(0.0031308));
}

// CSS Color 4 linear Display P3 / Rec. 2020 -> extended linear sRGB (D65).
fn p3_to_srgb_linear(c: vec3<f32>) -> vec3<f32> {
    return vec3<f32>(1.2249402 * c.r - 0.22494018 * c.g, -0.042056955 * c.r + 1.042057 * c.g, -0.019637555 * c.r - 0.07863605 * c.g + 1.0982736 * c.b);
}
fn bt2020_to_srgb_linear(c: vec3<f32>) -> vec3<f32> {
    return vec3<f32>(1.660491 * c.r - 0.5876411 * c.g - 0.07284986 * c.b, -0.12455048 * c.r + 1.1328999 * c.g - 0.008349422 * c.b, -0.018150764 * c.r - 0.1005789 * c.g + 1.1187297 * c.b);
}

// Wraps integer texel index `k` into `[0, n)` (`n >= 1`) so wrapped images never bleed into
// neighbouring atlas slots: 3 = Repeat, 4 = Mirror (period 2n), otherwise Extend (2, clamp).
fn wrap_texel(k: i32, n: i32, mode: u32) -> i32 {
    if (mode == 3u) {
        var m = k % n;
        if (m < 0) {
            m = m + n;
        }
        return m;
    }
    if (mode == 4u) {
        let p = 2 * n;
        var m = k % p;
        if (m < 0) {
            m = m + p;
        }
        if (m >= n) {
            return p - 1 - m;
        }
        return m;
    }
    return clamp(k, 0, n - 1);
}

// A layer composite's round hole (`El::cutout_circle`): centre `h.xy`, clear within `h.z`, whole
// from `h.w`, linear between and at least a pixel wide; none when `h.w` is zero.
fn hole_alpha(p: vec2<f32>, h: vec4<f32>) -> f32 {
    if (h.w <= 0.0) { return 1.0; }
    return clamp((length(p - h.xy) - (h.z + h.w) * 0.5) / max(h.w - h.z, 1.0) + 0.5, 0.0, 1.0);
}

"""#

    private static let vertexClipMSL = """
    // Restrict rasterization to the visible part of axis-aligned quads.
    // A single pixel on each side preserves antialiasing and partial clips.
    static inline void clip_quad(thread float2 &lo, thread float2 &hi, float4 clip) {
        bool clipFinite = all((as_type<uint4>(clip) & uint4(0x7F800000u)) < uint4(0x71000000u));
        bool quadFinite = all((as_type<uint4>(float4(lo, hi)) & uint4(0x7F800000u)) < uint4(0x7F800000u));
        if (clipFinite && quadFinite) {
            if (any(clip.zw <= clip.xy)) {
                hi = lo;
            } else {
                lo = max(lo, clip.xy - 1.0);
                hi = min(hi, clip.zw + 1.0);
                if (any(hi <= lo)) hi = lo;
            }
        }
    }
    """

    /// Shared MSL clip math (`clip.wgsl`), prepended to Rune shaders and usable by custom Metal compositors.
    public static let clipMSL: String = """
    constant float CONTINUOUS_K = 1.52866483;

    static inline float sd_continuous(float2 p, float2 halfSize, float r) {
        float e = CONTINUOUS_K * r;
        float2 q = halfSize - abs(p);
        float2 v = float2(e) - q;
        if (v.x <= 0.0 || v.y <= 0.0) { return max(-q.x, -q.y); }
        float u = atan2(v.y, v.x) * (4.0 / 3.14159265) - 1.0;
        float u2 = u * u;
        return length(v) - e * (1.14602295 + u2 * (-0.37573161 + u2 * (0.30796609 - 0.07724354 * u2)));
    }

    static inline float sd_rounded(float2 p, float2 halfSize, float4 radii) {
        float r = radii.x;
        if (p.x > 0.0) {
            r = select(radii.y, radii.z, p.y > 0.0);
        } else {
            r = select(radii.x, radii.w, p.y > 0.0);
        }
        if (r < 0.0) {
            return sd_continuous(p, halfSize, min(-r, min(halfSize.x, halfSize.y)));
        }
        r = min(r, min(halfSize.x, halfSize.y));
        float2 q = abs(p) - halfSize + float2(r);
        return min(max(q.x, q.y), 0.0) + length(max(q, float2(0.0))) - r;
    }

    static inline float clip_ramp(float d, float fade) {
        if (fade == 0.0) {
            return clamp(d + 0.5, 0.0, 1.0);
        }
        float x = clamp(d / abs(fade), 0.0, 1.0);
        if (fade < 0.0) {
            return x;
        }
        return x * x * (3.0 - 2.0 * x);
    }

    static inline float ramp_stops(float d, float fade, float4 ts, float4 ys) {
        if (fade == 0.0) {
            return clamp(d + 0.5, 0.0, 1.0);
        }
        float w = abs(fade);
        if (d >= w) { return 1.0; }
        if (d <= 0.0) { return 0.0; }
        float x = d / w;
        float px = 0.0;
        float py = 0.0;
        for (uint k = 0u; k < 4u; k++) {
            float nx = ts[k];
            float ny = ys[k];
            if (x <= nx) {
                float span = nx - px;
                if (span > 1e-6) {
                    return mix(py, ny, (x - px) / span);
                }
                return ny;
            }
            px = nx;
            py = ny;
        }
        return 1.0;
    }

    static inline float4 unpack_clip_radii(uint w) {
        if (w == 0u) { return float4(0.0); }
        if ((w & 0x60000000u) != 0x60000000u) {
            return float4(as_type<float>(w));
        }
        float step = select(0.5, 2.0, (w & 0x10000000u) != 0u);
        float sgn = select(1.0, -1.0, (w & 0x80000000u) != 0u);
        return float4(
            float(w & 0x7fu),
            float((w >> 7u) & 0x7fu),
            float((w >> 14u) & 0x7fu),
            float((w >> 21u) & 0x7fu)
        ) * (step * sgn);
    }

    static inline float unpack_f16(uint h) {
        uint sign = (h & 0x8000u) << 16u;
        uint exp = (h >> 10u) & 0x1Fu;
        uint mant = h & 0x03FFu;
        uint sub = sign | as_type<uint>(float(mant) * (1.0 / 16777216.0));
        uint norm = sign | ((exp + 112u) << 23u) | (mant << 13u);
        uint inf_nan = sign | 0x7F800000u | (mant << 13u) | select(0u, 0x00400000u, mant != 0u);
        return as_type<float>(select(select(norm, inf_nan, exp == 31u), sub, exp == 0u));
    }

    static inline float2 unpack_f16x2(uint packed) {
        return float2(unpack_f16(packed & 0xFFFFu), unpack_f16(packed >> 16u));
    }

    static inline float clip_alpha_stops(float2 p, float4 c, uint4 packed, float2 stops) {
        float4 f = float4(0.0);
        if ((packed.x | packed.y) != 0u) {
            f = float4(unpack_f16x2(packed.x), unpack_f16x2(packed.y));
        }
        float4 hard = float4(p - c.xy, c.zw - p);
        float alpha = 1.0;
        if (packed.z == 0u) {
            alpha = clip_ramp(hard.x, f.x) * clip_ramp(hard.y, f.y) * clip_ramp(hard.z, f.z) * clip_ramp(hard.w, f.w);
        } else if ((packed.z & 0x80808080u) == 0u) {
            for (uint edge = 0u; edge < 4u; edge++) {
                uint off_u = (packed.z >> (edge * 8u)) & 0x7Fu;
                float a;
                if (off_u >= 127u) {
                    a = clip_ramp(hard[edge], 0.0);
                } else if (off_u > 0u) {
                    float offset = float(off_u) * (1.0 / 127.0);
                    a = min(clip_ramp(hard[edge], 0.0), clip_ramp(hard[edge] + offset * abs(f[edge]), f[edge]));
                } else {
                    a = clip_ramp(hard[edge], f[edge]);
                }
                alpha *= a;
            }
        } else {
            uint lo = uint(stops.x + 0.5);
            uint hi = uint(stops.y + 0.5);
            float4 ts = float4(
                float(lo & 0xFFu),
                float((lo >> 16u) & 0xFFu),
                float((hi >> 8u) & 0xFFu),
                200.0
            ) * (1.0 / 200.0);
            float4 ys = float4(
                float((lo >> 8u) & 0xFFu),
                float(hi & 0xFFu),
                float((hi >> 16u) & 0xFFu),
                200.0
            ) * (1.0 / 200.0);
            for (uint edge = 0u; edge < 4u; edge++) {
                uint raw_off = (packed.z >> (edge * 8u)) & 0xFFu;
                bool is_stops = (raw_off & 0x80u) != 0u;
                uint off_u = raw_off & 0x7Fu;
                float a;
                if (off_u >= 127u) {
                    a = clip_ramp(hard[edge], 0.0);
                } else if (off_u > 0u) {
                    float shifted = hard[edge] + (float(off_u) * (1.0 / 127.0)) * abs(f[edge]);
                    float r = is_stops ? ramp_stops(shifted, f[edge], ts, ys) : clip_ramp(shifted, f[edge]);
                    a = min(clip_ramp(hard[edge], 0.0), r);
                } else if (is_stops) {
                    a = ramp_stops(hard[edge], f[edge], ts, ys);
                } else {
                    a = clip_ramp(hard[edge], f[edge]);
                }
                alpha *= a;
            }
        }
        if (packed.w != 0u) {
            float2 halfSize = (c.zw - c.xy) * 0.5;
            alpha *= clamp(0.5 - sd_rounded(p - c.xy - halfSize, halfSize, unpack_clip_radii(packed.w)), 0.0, 1.0);
        }
        return alpha;
    }

    static inline float clip_alpha(float2 p, float4 c, uint4 packed) {
        return clip_alpha_stops(p, c, packed, float2(0.0));
    }
    """

    /// Faithful MSL translation of `clip.wgsl` + `shader.wgsl` + `gpu/springs.wgsl`.
    public static let shaderMSL = frameShader(extended: false)
    static let extendedPaintMSL = frameShader(extended: true)
    static let inlineCutoutMSL = frameShader(extended: true, cutout: true)

    /// Slanted SDF masks and wide-gamut images use an extended variant.
    /// The ordinary shader omits these helpers and their extra branches.
    static let extendedColorMSL = """

    static inline float3 image_linear_srgb(float3 c, uint flags) {
        if ((flags & 40u) == 8u) {
            return float3(1.2249402 * c.r - 0.22494018 * c.g,
                -0.042056955 * c.r + 1.042057 * c.g,
                -0.019637555 * c.r - 0.07863605 * c.g + 1.0982736 * c.b);
        }
        if ((flags & 32u) != 0u) {
            return float3(1.660491 * c.r - 0.5876411 * c.g - 0.07284986 * c.b,
                -0.12455048 * c.r + 1.1328999 * c.g - 0.008349422 * c.b,
                -0.018150764 * c.r - 0.1005789 * c.g + 1.1187297 * c.b);
        }
        return c;
    }
    """

    static func slantedMSL(distance: String) -> String {
        """

        static inline float sd_slanted(float2 p, float2 h, float4 radii, float tangent) {
            if (h.y <= 0.0 || tangent == 0.0 || !isfinite(tangent)) return \(distance)(p, h, radii);
            float t = clamp(tangent, -h.x/h.y, h.x/h.y);
            float inv = rsqrt(1.0 + t*t);
            float x = max(0.0, h.x - abs(t)*h.y);
            return \(distance)(float2((p.x + t*p.y)*inv, p.y), float2(x*inv, h.y), radii);
        }
        """
    }

    static let decorationLineMSL = """

    // Analytic coverage for a dotted, dashed or wavy text line.
    static inline float deco_line_cov(float2 local, float2 size, float thickness, float4 pattern) {
        if (thickness <= 0.0 || size.x <= 0.0 || size.y <= 0.0) {
            return 0.0;
        }
        float hx = clamp(min(size.x, local.x + 0.5) - max(0.0, local.x - 0.5), 0.0, 1.0);
        if (hx <= 0.0) {
            return 0.0;
        }
        float period = max(pattern.x, 1.0);
        float y_mid = local.y - size.y * 0.5;
        float hw = thickness * 0.5;
        float r = max(hw, 0.5);
        float weight = min(thickness, 1.0);
        if (pattern.w < 1.5) {
            float u = local.x + pattern.z;
            float dx = u - (floor(u / period) + 0.5) * period;
            float d = length(float2(dx, y_mid)) - r;
            return clamp(0.5 - d, 0.0, 1.0) * weight * hx;
        }
        if (pattern.w < 2.5) {
            float dash = clamp(pattern.y, 0.0, period);
            float hy = clamp(min(hw, y_mid + 0.5) - max(-hw, y_mid - 0.5), 0.0, 1.0);
            if (dash >= period) {
                return hx * hy;
            }
            float a = local.x + pattern.z - dash * 0.5;
            float m = a - period * floor(a / period + 0.5);
            float dh = dash * 0.5;
            float cx = clamp(min(dh, m + 0.5) - max(-dh, m - 0.5), 0.0, 1.0);
            return cx * hx * hy;
        }
        float amp = max(pattern.y, 0.0);
        float half_p = period * 0.5;
        float quarter_p = period * 0.25;
        float k = 6.2831853 / period;
        float x = local.x + pattern.z;
        float u = x - period * floor(x / period);
        float y = y_mid;
        if (u >= half_p) {
            u = u - half_p;
            y = -y;
        }
        if (u > quarter_p) {
            u = half_p - u;
        }
        float hm = quarter_p * 0.5;
        float t = 0.0;
        float best = u * u + y * y;
        float dy1 = amp * 0.70710678 - y;
        float d1 = (hm - u) * (hm - u) + dy1 * dy1;
        if (d1 < best) {
            best = d1;
            t = hm;
        }
        float dy2 = amp - y;
        float d2 = (quarter_p - u) * (quarter_p - u) + dy2 * dy2;
        if (d2 < best) {
            best = d2;
            t = quarter_p;
        }
        float dy3 = -amp * 0.70710678 - y;
        float d3 = (-hm - u) * (-hm - u) + dy3 * dy3;
        if (d3 < best) {
            t = -hm;
        }
        float s0 = sin(k * t);
        float c0 = cos(k * t);
        float f0 = amp * s0 - y;
        float fp0 = amp * k * c0;
        t = clamp(t - ((t - u) + f0 * fp0) / (1.0 + fp0 * fp0), -quarter_p, quarter_p);
        float s1 = sin(k * t);
        float c1 = cos(k * t);
        float f1 = amp * s1 - y;
        float fp1 = amp * k * c1;
        t = clamp(t - ((t - u) + f1 * fp1) / (1.0 + fp1 * fp1), -quarter_p, quarter_p);
        float dist = length(float2(t - u, amp * sin(k * t) - y));
        return clamp(0.5 - (dist - r), 0.0, 1.0) * weight * hx;
    }
    """

    private static func frameShader(extended: Bool, cutout: Bool = false) -> String {
        let scopeType = cutout
            ? "struct InlineCutout { float4 clip; uint4 fade; uint4 meta; float4 holes[4]; };\n" : ""
        let scopeArg = cutout ? ", constant InlineCutout &scope [[buffer(4)]]" : ""
        let scopeClip = cutout ? """

            clip *= clip_alpha_stops(screen, scope.clip, scope.fade, g.flags.zw);
            clip *= hole_alpha(screen, scope.holes[0]) * hole_alpha(screen, scope.holes[1])
                  * hole_alpha(screen, scope.holes[2]) * hole_alpha(screen, scope.holes[3]);
        """ : ""
        let leafKind = cutout ? "i.params.y == 7.0 ? 7.0 : 0.0" : "i.params.y"
        let functions = extended ? extendedColorMSL + slantedMSL(distance: "sd_rounded") + decorationLineMSL : ""
        let imageFlags = extended ? ", uint flags, uint automaticSRGB" : ""
        let transferArg = extended ? ", constant uint &automaticSRGB [[buffer(3)]]" : ""
        // Flag 128 already routes opaque images through extended paint. Keep
        // the precompiled ordinary and LCD libraries byte-for-byte unchanged.
        let rawLinear = extended ? """

                if (automaticSRGB == 2u && (flags & 16u) == 0u) {
                    if (g.flags.x > 0.5 && (flags & 40u) == 0u) {
                        if (!premultiplied) { return float4(c.rgb * c.a, c.a); }
                        if (c.a <= 0.0) { return float4(0.0); }
                        if (c.a >= 1.0) { return c; }
                    }
                    c.rgb = select(pow((c.rgb + 0.055) / 1.055, float3(2.4)), c.rgb / 12.92, c.rgb <= float3(0.04045));
                } else if ((flags & 16u) != 0u && automaticSRGB == 1u) {
                    c.rgb = srgb_encode(float4(c.rgb, 1.0)).rgb;
                }
        """ : ""
        let imagePosition = extended
            ? "i.uv.xy + (screen - i.rect.xy) * i.uv.zw / i.rect.zw"
            : "i.uv.xy + coords * i.uv.zw"
        let opaqueTap = extended ? """

                                bool opaque = (flags & 128u) != 0u;
                                bool tapped = false;
                                if (automaticSRGB == 2u && g.flags.x > 0.5 && (flags & 56u) == 0u && (opaque || !premultiplied)) {
                                    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
                                    c = images.sample(linearSampler, (pixel + 0.5) / size, level(0.0));
                                    tapped = opaque || c.a >= 1.0;
                                }
                                if (!tapped) {
        """ : ""
        let endOpaqueTap = extended ? "\n                        }" : ""
        let sampleFlags = extended ? ", flags, automaticSRGB" : ""
        let convertImage = extended ? "\n        lin = image_linear_srgb(lin, flags);" : ""
        let linearImage = extended ? """

                        if (g.flags.x <= 0.5) c.rgb = image_linear_srgb(c.rgb, flags);
                        if ((flags & 64u) != 0u) {
                            if (g.flags.x > 0.5) {
                                c.rgb = max(float3(c.a) - c.rgb, float3(0.0));
                            } else if (c.a > 0.0) {
                                float3 x = saturate(c.rgb / c.a);
                                float3 inv = 1.0 - select(1.055 * pow(x, float3(1.0 / 2.4)) - 0.055, 12.92 * x, x <= float3(0.0031308));
                                c.rgb = select(pow((inv + 0.055) / 1.055, float3(2.4)), inv / 12.92, inv <= float3(0.04045)) * c.a;
                            }
                        }
        """ : ""
        let leanBox = extended ? "\n        bool slanted = i.uv.z == 0.0 && i.uv.w < 0.0;\n        if (slanted) d = sd_slanted(screen - center, halfSize, i.radii, i.uv.x);" : ""
        let styledLine = extended ? """
         else if (kind > 9.5 && i.uv.w > 0.5) {
                    col = i.fill * deco_line_cov(screen - i.rect.xy, i.rect.zw, i.params.x, i.uv);
                }
        """ : ""
        let leanGradient = extended ? "\n            if (i.uv.z == 0.0) d = sd_slanted(screen - center, halfSize, i.radii, i.uv.w);" : ""
        return """
    #include <metal_stdlib>
    using namespace metal;

    \(vertexClipMSL)
    \(clipMSL)\(functions)

    struct RenderGlobals {
        float2 viewport;
        float2 pad;
        float4 flags;
        float4 projection;
    };

    struct RenderInstanceIn {
        float4 rect;
        float4 radii;
        float4 fill;
        float4 border;
        float4 params;
        float4 uv;
        float4 clip;
        uint4 fade;
    };

    struct RenderOut {
        float4 pos [[position]];
        float2 p;
        float4 rect [[flat]];
        float4 radii [[flat]];
        float4 fill [[flat]];
        float4 border [[flat]];
        float4 params [[flat]];
        float4 uv [[flat]];
        float4 clip [[flat]];
        uint4 fade [[flat]];
    };

    static inline RenderOut base_vs(RenderInstanceIn i, uint vi, constant RenderGlobals &g) {
        float2 corner = float2(float(vi & 1u), float(vi >> 1u));
        float kind = i.params.y;
        float grow = 1.0 + i.params.z * 2.0;
        if (kind > 0.5 && kind < 1.5) {
            grow = i.params.z * 3.0 + 1.0;
        } else if (kind > 1.5 && kind < 2.5) {
            grow = 0.0;
        } else if (kind > 2.5 && kind < 3.5) {
            grow = 1.0;
        } else if (kind > 4.5 && kind < 9.5) {
            grow = 1.0;
        }
        float2 lo = i.rect.xy - float2(grow);
        float2 sz = select(i.rect.zw + float2(2.0 * grow), float2(0.0), kind > 11.5);
        float2 hi = lo + sz;
        if (kind < 1.5 && i.uv.z < 0.0) {
            lo = max(lo, i.rect.xy + i.uv.xy);
            hi = max(min(hi, i.rect.xy + float2(-i.uv.z, i.uv.w)), lo);
        }
        bool rotated = (kind > 1.5 && kind < 2.5 && i.params.x != 0.0) ||
                       (kind > 7.5 && kind < 8.5 && i.border.y != 0.0);
        if (!rotated) clip_quad(lo, hi, i.clip);
        float2 p = select(lo, hi, corner > float2(0.5));
        float2 screen = p;
        if (kind > 1.5 && kind < 2.5 && i.params.x != 0.0) {
            float2 center = i.rect.xy + i.rect.zw * 0.5;
            float2 q = p - center;
            float c = cos(i.params.x);
            float s = sin(i.params.x);
            screen = center + float2(c * q.x - s * q.y, s * q.x + c * q.y);
        }
        if (kind > 7.5 && kind < 8.5 && i.border.y != 0.0) {
            float2 q = p - i.border.zw;
            float c = cos(i.border.y);
            float s = sin(i.border.y);
            screen = i.border.zw + float2(c * q.x - s * q.y, s * q.x + c * q.y);
        }
        RenderOut o;
        float2 size_px = select(g.viewport, g.projection.zw, g.projection.z > 0.0);
        float2 local = screen - g.projection.xy;
        o.pos = float4(local.x / size_px.x * 2.0 - 1.0, 1.0 - local.y / size_px.y * 2.0, 0.0, 1.0);
        o.p = p;
        o.rect = i.rect;
        o.radii = i.radii;
        o.fill = i.fill;
        o.border = i.border;
        o.params = i.params;
        o.uv = i.uv;
        o.clip = i.clip;
        o.fade = i.fade;
        return o;
    }

    vertex RenderOut vs(
        uint vi [[vertex_id]],
        uint iid [[instance_id]],
        constant RenderInstanceIn *instances [[buffer(0)]],
        constant RenderGlobals &g [[buffer(1)]]
    ) {
        return base_vs(instances[iid], vi, g);
    }

    // --- GPU Springs (`gpu/springs.wgsl`) ---
    struct SpringTrack {
        float4 abcd;
        float2 rates;
        float goal;
        uint kind;
        float2 start;
        float duration;
        float pad;
    };

    struct SpringNode {
        SpringTrack x;
        SpringTrack y;
        SpringTrack opacity;
    };

    static inline float spring_exp(float x) {
        if (x < -87.0) { return 0.0; }
        float xc = clamp(x, -87.0, 88.0);
        float k = rint(xc * 1.4426950408889634);
        float r = fma(-k, 0.0000014286068, fma(-k, 0.69314575, xc));
        float r2 = r * r;
        float a = 1.0 + r;
        float b = fma(r, 1.0 / 6.0, 0.5);
        float c = fma(r, 1.0 / 120.0, 1.0 / 24.0);
        float p = fma(r2, fma(r2, fma(r2, 1.0 / 720.0, c), b), a);
        return p * as_type<float>(uint(int(k) + 127) << 23u);
    }

    static inline float2 spring_sample(SpringTrack s, float2 time) {
        float whole = float(int(time.x) - int(s.start.x));
        float t = max(whole + (time.y - s.start.y), 0.0);
        if (s.kind == 0u || t >= s.duration) { return float2(s.goal, 0.0); }
        float4 c = s.abcd;
        if (s.kind == 1u) {
            float e = exp(-s.rates.x * t);
            float co = cos(s.rates.y * t);
            float si = sin(s.rates.y * t);
            return float2(s.goal + e * (c.x * co + c.y * si), e * (c.z * co + c.w * si));
        }
        if (s.kind == 2u) {
            float e = exp(-s.rates.x * t);
            return float2(s.goal + (c.x + c.y * t) * e, (c.z + c.w * t) * e);
        }
        float e1 = spring_exp(c.z * t);
        float e2 = spring_exp(c.w * t);
        return float2(s.goal + (c.x * e1 + c.y * e2), c.x * c.z * e1 + c.y * c.w * e2);
    }

    vertex RenderOut vs_springs(
        uint vi [[vertex_id]],
        uint iid [[instance_id]],
        constant RenderInstanceIn *instances [[buffer(0)]],
        constant RenderGlobals &g [[buffer(1)]],
        constant SpringNode *spring_nodes [[buffer(2)]],
        constant uint *spring_ids [[buffer(3)]]
    ) {
        SpringNode node = spring_nodes[spring_ids[iid]];
        float2 time = g.pad;
        float2 offset = float2(spring_sample(node.x, time).x, spring_sample(node.y, time).x);
        float alpha = clamp(spring_sample(node.opacity, time).x, 0.0, 1.0);
        RenderInstanceIn i = instances[iid];
        float kind = i.params.y;
        i.rect = float4(i.rect.xy + offset, i.rect.zw);
        // Match CPU opacity folding (`render/instance.rs` `Kind::opacity_fields` / `Instance::scale_opacity`, `#2148`):
        // - Scale `fill` on every colour-bearing kind (not LayerEnd (9) or Effect (12)).
        // - Scale `border` ONLY on Rect (0), Gradient (4), Dashed (10), and Radial (11).
        // - Scale `uv` ONLY on Gradient (4).
        // - Scale `params.w` ONLY on Rect (0) and Gradient (4).
        if (!(kind > 8.5 && kind < 9.5) && !(kind > 11.5 && kind < 12.5)) {
            i.fill *= alpha;
        }
        if (kind < 0.5) {
            i.border *= alpha;
            i.params.w *= alpha;
        } else if (kind > 3.5 && kind < 4.5) {
            i.border *= alpha;
            i.uv *= alpha;
            i.params.w *= alpha;
        } else if (kind > 9.5 && kind < 11.5) {
            i.border *= alpha;
        }
        // Outline glyphs (kind 2, radii.w > 0) keep their pen in screen-space device pixels in `radii.xy`.
        if (kind > 1.5 && kind < 2.5 && i.radii.w > 0.0) {
            i.radii = float4(i.radii.xy + offset, i.radii.zw);
        }
        // Vector endpoints are screen-space geometry, unlike image/glyph atlas UVs.
        if (kind > 4.5 && kind < 6.5) {
            i.radii += float4(offset, offset);
            if (kind > 5.5) { i.uv = float4(i.uv.xy + offset, i.uv.zw); }
        }
        // Wrapped images (kind 7, params.w > 1.5) store their placed rect in screen-space device pixels in `border`.
        if (kind > 6.5 && kind < 7.5 && i.params.w > 1.5) {
            i.border = float4(i.border.xy + offset, i.border.zw);
        }
        return base_vs(i, vi, g);
    }

    // --- Fragment helpers (`shader.wgsl:111-358`) ---
    static inline float gaussian(float x, float sigma) {
        return exp(-(x * x) / (2.0 * sigma * sigma)) / (sqrt(2.0 * 3.14159265) * sigma);
    }

    static inline float2 erf2(float2 x) {
        float2 s = sign(x);
        float2 a = abs(x);
        float2 r = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
        r = r * r;
        return s - s / (r * r);
    }

    static inline float shadow_x(float x, float y, float sigma, float4 radii, float2 halfSize) {
        float2 corner = select(radii.xy, radii.wz, y > 0.0);
        float2 delta = min(float2(halfSize.y) - corner - float2(abs(y)), float2(0.0));
        float2 curved = float2(halfSize.x) - corner + sqrt(max(float2(0.0), corner * corner - delta * delta));
        float2 integral = 0.5 + 0.5 * erf2((x + float2(-curved.y, curved.x)) * (sqrt(0.5) / sigma));
        return integral.y - integral.x;
    }

    constant float SHADOW_INSIDE = 0.99863125;

    static inline float shadow_fn(float2 p, float2 halfSize, float sigma, float4 radii) {
        float corner = max(max(radii.x, radii.y), max(radii.z, radii.w));
        if (abs(p.x) <= halfSize.x - 6.0 * sigma && abs(p.y) <= halfSize.y - corner - 6.0 * sigma) {
            return SHADOW_INSIDE;
        }
        float lo = p.y - halfSize.y;
        float hi = p.y + halfSize.y;
        float start = clamp(-3.0 * sigma, lo, hi);
        float end = clamp(3.0 * sigma, lo, hi);
        float step = (end - start) / 4.0;
        float y = start + step * 0.5;
        float v = 0.0;
        for (int k = 0; k < 4; k = k + 1) {
            v = v + shadow_x(p.x, p.y - y, sigma, radii, halfSize) * gaussian(y, sigma) * step;
            y = y + step;
        }
        return v;
    }

    static inline float segment_fn(float2 p, float2 a, float2 b, float hw, bool roundCap) {
        float2 ba = b - a;
        float len = length(ba);
        if (len < 1e-4) {
            if (!roundCap) { return 0.0; }
            float eff_hw = max(hw, 0.5);
            return min(2.0 * hw, 1.0) * clamp(0.5 - (length(p - a) - eff_hw), 0.0, 1.0);
        }
        float2 u = ba / len;
        float2 q = p - a;
        float along = dot(q, u);
        float perp = abs(q.x * u.y - q.y * u.x);
        float eff_hw = max(hw, 0.5);
        float weight = min(2.0 * hw, 1.0);
        if (roundCap) {
            float clamped = clamp(along, 0.0, len);
            return weight * clamp(0.5 - (length(q - u * clamped) - eff_hw), 0.0, 1.0);
        } else {
            float2 edge = float2(abs(along - len * 0.5) - len * 0.5, perp - eff_hw);
            float d = min(max(edge.x, edge.y), 0.0) + length(max(edge, float2(0.0)));
            return weight * clamp(0.5 - d, 0.0, 1.0);
        }
    }

    static inline float edge_fn(float2 p, float2 a, float2 b, float2 c) {
        float2 e = b - a;
        float l = max(length(e), 1e-6);
        float2 n = float2(-e.y, e.x) / l;
        float s = select(-1.0, 1.0, dot(c - a, n) >= 0.0);
        return dot(p - a, n) * s;
    }

    static inline bool owns_fn(float2 p, float2 a, float2 b, float2 c) {
        bool swap = a.x > b.x || (a.x == b.x && a.y > b.y);
        float2 lo = select(a, b, swap);
        float2 hi = select(b, a, swap);
        float2 e = hi - lo;
        float side = e.x * (c.y - lo.y) - e.y * (c.x - lo.x);
        float v = e.x * (p.y - lo.y) - e.y * (p.x - lo.x);
        if (side > 0.0) {
            return v >= 0.0;
        }
        return v < 0.0;
    }

    static inline float soft_fn(float2 p, float2 a, float2 b, float2 c) {
        float d = edge_fn(p, a, b, c);
        float2 e = b - a;
        float t = dot(p - a, e) / max(dot(e, e), 1e-6);
        if (t < 0.0 || t > 1.0) {
            return select(0.0, 1.0, d >= 0.0);
        }
        return clamp(d + 0.5, 0.0, 1.0);
    }

    static inline float triangle_fn(float2 p, float2 a, float2 b, float2 c, uint aa) {
        float cov = 1.0;
        if ((aa & 1u) == 1u) {
            cov = cov * soft_fn(p, a, b, c);
        } else if (!owns_fn(p, a, b, c)) {
            return 0.0;
        }
        if ((aa & 2u) == 2u) {
            cov = cov * soft_fn(p, b, c, a);
        } else if (!owns_fn(p, b, c, a)) {
            return 0.0;
        }
        if ((aa & 4u) == 4u) {
            cov = cov * soft_fn(p, c, a, b);
        } else if (!owns_fn(p, c, a, b)) {
            return 0.0;
        }
        return cov;
    }

    static inline float4 srgb_encode(float4 c) {
        if (c.a <= 0.0) { return float4(0.0); }
        float3 u = clamp(c.rgb / c.a, float3(0.0), float3(1.0));
        float3 enc = select(pow(u, float3(1.0 / 2.4)) * 1.055 - float3(0.055), u * 12.92, u <= float3(0.0031308));
        return float4(enc * c.a, c.a);
    }

    static inline float4 image_texel(int2 t, bool premultiplied, texture2d<float> images, constant RenderGlobals &g\(imageFlags)) {
        float4 c = images.read(uint2(t));\(rawLinear)
        if (g.flags.x > 0.5) {
            if (c.a <= 0.0) { return float4(0.0); }
            float3 lin = select(c.rgb, c.rgb / c.a, premultiplied);\(convertImage)
            return float4(srgb_encode(float4(lin, 1.0)).rgb * c.a, c.a);
        }
        if (premultiplied) { return c; }
        return float4(c.rgb * c.a, c.a);
    }

    // Wraps integer texel index `k` into `[0, n)` (`n >= 1`): 3 = Repeat, 4 = Mirror (period 2n), else Extend (2, clamp).
    static inline int wrap_texel(int k, int n, uint mode) {
        if (mode == 3u) {
            int m = k % n;
            if (m < 0) { m = m + n; }
            return m;
        }
        if (mode == 4u) {
            int p = 2 * n;
            int m = k % p;
            if (m < 0) { m = m + p; }
            if (m >= n) { return p - 1 - m; }
            return m;
        }
        return clamp(k, 0, n - 1);
    }

    static inline float2 ring_arc(float2 p, float2 size, float4 radii, float bw) {
        float h = bw * 0.5;
        float2 halfSize = size * 0.5;
        float4 rc = max(min(abs(radii), float4(min(halfSize.x, halfSize.y))) - float4(h), float4(0.0));
        float4 e = rc + float4(h);
        float4 arc = rc * 1.5707964;
        float s_tr = max(size.x - bw - rc.x - rc.y, 0.0);
        float s_right = s_tr + arc.y;
        float s_br = s_right + max(size.y - bw - rc.y - rc.z, 0.0);
        float s_bottom = s_br + arc.z;
        float s_bl = s_bottom + max(size.x - bw - rc.z - rc.w, 0.0);
        float s_left = s_bl + arc.w;
        float s_tl = s_left + max(size.y - bw - rc.w - rc.x, 0.0);
        float top = p.x - e.x;
        float right = s_right + p.y - e.y;
        float bottom = s_bottom + size.x - e.z - p.x;
        float left = s_left + size.y - e.w - p.y;
        float s;
        if (p.x > halfSize.x) {
            if (p.y > halfSize.y) {
                float2 v = p - (size - float2(e.z));
                if (v.x > 0.0 && v.y > 0.0) { s = s_br + atan2(v.y, v.x) * rc.z; }
                else { s = select(bottom, right, size.x - p.x < size.y - p.y); }
            } else {
                float2 v = p - float2(size.x - e.y, e.y);
                if (v.x > 0.0 && v.y < 0.0) { s = s_tr + atan2(v.x, -v.y) * rc.y; }
                else { s = select(top, right, size.x - p.x < p.y); }
            }
        } else if (p.y > halfSize.y) {
            float2 v = p - float2(e.w, size.y - e.w);
            if (v.x < 0.0 && v.y > 0.0) { s = s_bl + atan2(-v.x, v.y) * rc.w; }
            else { s = select(bottom, left, p.x < size.y - p.y); }
        } else {
            float2 v = p - float2(e.x);
            if (v.x < 0.0 && v.y < 0.0) { s = s_tl + atan2(-v.y, -v.x) * rc.x; }
            else { s = select(top, left, p.x < p.y); }
        }
        return float2(s, s_tl + arc.x);
    }

    static inline float dash_cov(float s, float total, float3 d) {
        float nominal = d.x + d.y;
        float k = max(total, 0.001) / (max(floor(total / nominal + 0.5), 1.0) * nominal);
        float period = nominal * k;
        float dash = d.x * k;
        float a = s + d.z * k - dash * 0.5;
        float m = a - period * floor(a / period + 0.5);
        return clamp(dash * 0.5 - abs(m) + 0.5, 0.0, 1.0);
    }

    static inline float4 border_over(float4 fill, float4 edge, float d, float inner_d, float soft, float bw, float opacity, bool shrink) {
        float cov = clamp(0.5 - d / (soft * 2.0), 0.0, 1.0);
        float ring = max(cov - clamp(0.5 - inner_d / (soft * 2.0), 0.0, 1.0), 0.0);
        float hide = clamp(edge.a / clamp(opacity, 1e-6, 1.0), 0.0, 1.0);
        float under = clamp(0.5 - (d + select(0.0, bw * 0.5, shrink && hide > 0.999)) / (soft * 2.0), 0.0, 1.0);
        return edge * ring + fill * (under * (1.0 - hide * ring));
    }

    static inline float box_cov(float2 p, float2 halfSize, float4 radii) {
        float r = radii.x;
        if (p.x > 0.0) {
            r = select(radii.y, radii.z, p.y > 0.0);
        } else {
            r = select(radii.x, radii.w, p.y > 0.0);
        }
        if (r == 0.0) {
            float2 e = clamp(min(halfSize, p + float2(0.5)) - max(-halfSize, p - float2(0.5)), float2(0.0), float2(1.0));
            return e.x * e.y;
        }
        return clamp(0.5 - sd_rounded(p, halfSize, radii), 0.0, 1.0);
    }

    static inline float hole_alpha(float2 p, float4 h) {
        if (h.w <= 0.0) { return 1.0; }
        return clamp((length(p - h.xy) - (h.z + h.w) * 0.5) / max(h.w - h.z, 1.0) + 0.5, 0.0, 1.0);
    }

    // A texel of a layer, clamped to [0, 1] when `clamp_unit` is set (`Blend::PlusLighter`, `#1228`),
    // so bilinear filtering saturates each accumulated source texel before interpolation.
    static inline float4 layer_load(int2 t, bool clamp_unit, texture2d<float> images) {
        float4 c = images.read(uint2(t));
        return clamp_unit ? clamp(c, float4(0.0), float4(1.0)) : c;
    }

    static inline float4 layer_texel(int2 t, float2 size, bool clamp_unit, texture2d<float> images) {
        int2 dims = int2(images.get_width(), images.get_height());
        int2 bound = min(int2(size), dims);
        if (any(t < int2(0)) || any(t >= bound)) { return float4(0.0); }
        return layer_load(t, clamp_unit, images);
    }

    #ifdef RUNE_WINDFOIL
    static inline float4 rune_fragment(RenderOut i, constant RenderGlobals &g,
        constant SubpixelGeomUniforms &subpixelGeom,
        texture2d<float> atlas, texture2d<float> images, texture2d<uint> outlines, thread float4 &lcd_cov) {
    #else
    \(scopeType)fragment float4 fs(
        RenderOut i [[stage_in]],
        constant RenderGlobals &g [[buffer(1)]],
        texture2d<float> atlas [[texture(0)]],
        texture2d<float> images [[texture(1)]]\(transferArg)\(scopeArg)
    ) {
    #endif
        if (i.params.y > 7.5 && i.params.y < 8.5) {
            float2 screen = i.pos.xy + g.projection.xy;
            float2 p = screen - i.rect.xy;
            bool additive = (i.params.x == 1.0);
            float4 color;
            if (i.border.y != 0.0) {
                float2 q = screen - i.border.zw;
                float c = cos(i.border.y);
                float s = sin(i.border.y);
                p = i.border.zw + float2(c * q.x + s * q.y, c * q.y - s * q.x) - i.rect.xy;
                float2 local = p - float2(0.5);
                float2 base = floor(local);
                float2 f = local - base;
                int2 t0 = int2(base);
                color = mix(
                    mix(layer_texel(t0, i.rect.zw, additive, images), layer_texel(t0 + int2(1, 0), i.rect.zw, additive, images), f.x),
                    mix(layer_texel(t0 + int2(0, 1), i.rect.zw, additive, images), layer_texel(t0 + int2(1, 1), i.rect.zw, additive, images), f.x),
                    f.y
                );
            } else if (any(p < float2(0.0)) || any(p >= i.rect.zw)) {
                discard_fragment();
            } else if (i.uv.z > 0.0) {
                float2 local = p * i.uv.zw / i.rect.zw - float2(0.5);
                int2 hi = max(int2(i.uv.zw) - int2(1), int2(0));
                float2 base = floor(local);
                float2 f = local - base;
                int2 t0 = clamp(int2(base), int2(0), hi);
                int2 t1 = clamp(int2(base) + int2(1, 1), int2(0), hi);
                color = mix(
                    mix(layer_texel(t0, i.uv.zw, additive, images), layer_texel(int2(t1.x, t0.y), i.uv.zw, additive, images), f.x),
                    mix(layer_texel(int2(t0.x, t1.y), i.uv.zw, additive, images), layer_texel(t1, i.uv.zw, additive, images), f.x),
                    f.y
                );
            } else {
                color = layer_texel(int2(floor(p)), i.rect.zw, additive, images);
            }
            return color
                * i.fill.a
                * clip_alpha_stops(screen, i.clip, i.fade, g.flags.zw)
                * hole_alpha(screen, i.radii);
        }

        float kind = \(leafKind);
        if (kind > 11.5) { discard_fragment(); }
        // Fragment position is the rasterizer's exact pixel centre; interpolated `i.p` drifts by
        // subpixel ULPs on D3D12, turning exact 1.0 edge coverage into 1.0 - eps (which drops to
        // 1 - 1/2048 in Rgba16Float layer targets). Only rotated glyphs need interpolated `i.p`.
        float2 screen = i.pos.xy + g.projection.xy;
        float2 halfSize = i.rect.zw * 0.5;
        float2 center = i.rect.xy + halfSize;
        float4 col = float4(0.0);

        if (kind < 0.5) {
            float d = sd_rounded(screen - center, halfSize, i.radii);\(leanBox)
            float soft = max(i.params.z, 0.5);
            float bw = i.params.x;
            if (bw > 0.0) {
                float4 w = i.uv;
                bool sides = \(extended ? "!slanted && " : "")w.z >= 0.0 && any(w != float4(0.0));
                float inner_d = d + bw;
                if (sides) {
                    float2 ih = max(halfSize - float2(w.y + w.w, w.x + w.z) * 0.5, float2(0.0));
                    float2 ic = center + float2(w.w - w.y, w.x - w.z) * 0.5;
                    float4 cut = float4(max(w.x, w.w), max(w.x, w.y), max(w.z, w.y), max(w.z, w.w));
                    inner_d = sd_rounded(screen - ic, ih, sign(i.radii) * max(abs(i.radii) - cut, float4(0.0)));
                }
                col = border_over(i.fill, i.border, d, inner_d, soft, bw, i.params.w, !sides && \(extended ? "(slanted || any(i.radii != float4(0.0)))" : "any(i.radii != float4(0.0))"));
            } else {
                col = i.fill * clamp(0.5 - d / (soft * 2.0), 0.0, 1.0);
            }
        } else if (kind < 1.5) {
            float sigma = max(i.params.z, 0.01);
            float4 radii = min(abs(select(i.radii, i.radii.xxxx, i.uv.z > 0.0)), float4(min(halfSize.x, halfSize.y)));
            col = i.fill * shadow_fn(screen - center, halfSize, sigma, radii);
            if (i.uv.z > 0.0) {
                float2 hole = i.uv.zw * 0.5;
                col = col * clamp(0.5 + sd_rounded(screen - (i.rect.xy + i.uv.xy + hole), hole, float4(i.radii.w)), 0.0, 1.0);
            }
        } else if (kind > 6.5) {
            float d = sd_rounded(screen - center, halfSize, i.radii);
            if (kind > 10.5) {\(leanGradient)
                float soft = max(i.params.z, 0.5);
                float cov = clamp(0.5 - d / (soft * 2.0), 0.0, 1.0);
                float t0_raw = i.params.x;
                float t1_raw = i.params.w;
                bool lower_open = t0_raw >= 1.5;
                bool upper_open = t1_raw >= 1.5;
                float t0 = select(t0_raw, t0_raw - 2.0, lower_open);
                float t1 = select(t1_raw, t1_raw - 2.0, upper_open);
                float t;
                if (i.uv.z > 0.0) {
                    t = length((screen - i.rect.xy - i.uv.xy) / i.uv.zw);
                } else if (i.uv.z < 0.0) {
                    // Conic: uv = [cx, cy, -1, from_angle]; q.y == 0 handled explicitly so fast-math
                    // atan2(q.x, -0.0) never flips sign.
                    float2 q = screen - i.rect.xy - i.uv.xy;
                    float horiz = select(1.57079633, -1.57079633, q.x < 0.0);
                    float raw_a = select(atan2(q.x, -q.y), select(horiz, 0.0, q.x == 0.0), q.y == 0.0);
                    float turn = (raw_a - i.uv.w) * 0.159154943;
                    t = turn - floor(turn);
                } else {
                    t = 0.5 + dot(screen - center, i.uv.xy);
                }
                if ((lower_open && t < t0) || (upper_open && t >= t1)) {
                    col = float4(0.0);
                } else {
                    float u = select(clamp((t - t0) / (t1 - t0), 0.0, 1.0), select(0.0, 1.0, t >= t0), t1 <= t0 + 1e-6);
                    col = mix(i.fill, i.border, u) * cov;
                }
            }\(styledLine) else if (kind > 9.5) {
                float soft = max(i.params.z, 0.5);
                float bw = i.params.x;
                float ring = clamp(0.5 - d / (soft * 2.0), 0.0, 1.0) - clamp(0.5 - (d + bw) / (soft * 2.0), 0.0, 1.0);
                float t = clamp((screen.y - i.rect.y) / max(i.rect.w, 1.0), 0.0, 1.0);
                float2 arc = ring_arc(screen - i.rect.xy, i.rect.zw, i.radii, bw);
                col = mix(i.fill, i.border, t) * (ring * dash_cov(arc.x, arc.y, i.uv.xyz));
            } else {
                // Image (kind 7): params.z bitmask: bit 0 = premultiplied, bit 1 = tint, bit 2 = nearest.
                // params.w wrap mode: <= 1.5 clamps to image bounds; 2 = Extend, 3 = Repeat, 4 = Mirror via i.border.
                uint flags = uint(max(i.params.z, 0.0) + 0.5);
                bool premultiplied = (flags & 1u) != 0u;
                bool tinted = (flags & 2u) != 0u;
                bool nearest = (flags & 4u) != 0u;
                uint wrap = uint(max(i.params.w, 0.0) + 0.5);
                int2 atlasMax = max(int2(images.get_width(), images.get_height()) - int2(1), int2(0));
                float4 c;
                if (wrap <= 1u) {
                    float2 size = float2(images.get_width(), images.get_height());
                    float2 end = i.uv.xy + i.uv.zw;
                    bool hasBounds = all(i.border.zw > i.border.xy);
                    float2 lower = clamp(hasBounds ? i.border.xy : min(i.uv.xy, end), float2(0), size);
                    float2 upper = clamp(hasBounds ? i.border.zw : max(i.uv.xy, end), float2(0), size);
                    float2 lo_f = min(floor(lower + lower * 1.1920929e-7), size - 1.0);
                    float2 hi_f = clamp(ceil(upper - upper * 1.1920929e-7) - 1.0, lo_f, size - 1.0);
                    float2 coords = (screen - i.rect.xy) / i.rect.zw;
                    if (nearest) {
                        int2 t = clamp(int2(floor(\(imagePosition))), int2(lo_f), int2(hi_f));
                        c = image_texel(t, premultiplied, images, g\(sampleFlags));
                    } else {
                        float2 pixel = clamp(\(imagePosition) - 0.5, lo_f, hi_f);\(opaqueTap)
                        int2 t0 = int2(floor(pixel));
                        int2 t1 = min(t0 + int2(1), int2(hi_f));
                        float2 f = fract(pixel);
                        c = mix(
                            mix(image_texel(t0, premultiplied, images, g\(sampleFlags)), image_texel(int2(t1.x, t0.y), premultiplied, images, g\(sampleFlags)), f.x),
                            mix(image_texel(int2(t0.x, t1.y), premultiplied, images, g\(sampleFlags)), image_texel(t1, premultiplied, images, g\(sampleFlags)), f.x),
                            f.y
                        );\(endOpaqueTap)
                    }
                } else if (i.border.z > 0.0 && i.border.w > 0.0) {
                    int2 lo = clamp(int2(i.uv.xy), int2(0), atlasMax);
                    int2 hi = clamp(max(lo + int2(i.uv.zw) - int2(1), lo), lo, atlasMax);
                    int2 dim = hi - lo + int2(1);
                    float2 uv_pos = (screen - i.border.xy) * i.uv.zw / i.border.zw;
                    if (wrap == 2u) {
                        uv_pos = clamp(uv_pos, float2(-1.0), float2(dim) + float2(1.0));
                    } else {
                        float2 period = float2(dim) * select(1.0, 2.0, wrap == 4u);
                        if (abs(uv_pos.x) > 1048576.0) {
                            uv_pos.x = uv_pos.x - period.x * floor(uv_pos.x / period.x);
                        }
                        if (abs(uv_pos.y) > 1048576.0) {
                            uv_pos.y = uv_pos.y - period.y * floor(uv_pos.y / period.y);
                        }
                    }
                    if (nearest) {
                        int2 b = int2(floor(uv_pos));
                        int2 t = lo + int2(wrap_texel(b.x, dim.x, wrap), wrap_texel(b.y, dim.y, wrap));
                        c = image_texel(t, premultiplied, images, g\(sampleFlags));
                    } else {
                        float2 local = uv_pos - float2(0.5);
                        float2 base = floor(local);
                        float2 f = local - base;
                        int2 b = int2(base);
                        int tx0 = lo.x + wrap_texel(b.x, dim.x, wrap);
                        int ty0 = lo.y + wrap_texel(b.y, dim.y, wrap);
                        int tx1 = lo.x + wrap_texel(b.x + 1, dim.x, wrap);
                        int ty1 = lo.y + wrap_texel(b.y + 1, dim.y, wrap);
                        c = mix(
                            mix(image_texel(int2(tx0, ty0), premultiplied, images, g\(sampleFlags)), image_texel(int2(tx1, ty0), premultiplied, images, g\(sampleFlags)), f.x),
                            mix(image_texel(int2(tx0, ty1), premultiplied, images, g\(sampleFlags)), image_texel(int2(tx1, ty1), premultiplied, images, g\(sampleFlags)), f.x),
                            f.y
                        );
                    }
                } else {
                    c = float4(0.0);
                }
                float cov = clamp(0.5 - d, 0.0, 1.0);
                if (tinted) {
                    col = i.fill * (c.a * cov);
                } else {\(linearImage)
                    col = c * (i.fill.a * cov);
                }
            }
        } else if (kind > 4.5 && kind < 5.5) {
            col = i.fill * segment_fn(screen, i.radii.xy, i.radii.zw, i.params.x, i.params.z > 0.5);
        } else if (kind > 5.5 && kind < 6.5) {
            col = i.fill * triangle_fn(screen, i.radii.xy, i.radii.zw, i.uv.xy, uint(i.params.x + 0.5));
        } else if (kind > 2.5) {
            if (kind < 3.5) {
                float spread = i.params.x;
                float2 ih = max(halfSize - float2(spread), float2(0.0));
                float2 q = screen - center - i.uv.xy;
                float lit;
                if (i.params.z < 0.3) {
                    lit = box_cov(q, ih, sign(i.radii) * max(abs(i.radii) - float4(spread), float4(0.0)));
                } else {
                    float4 radii = max(min(abs(i.radii) - float4(spread), float4(min(ih.x, ih.y))), float4(0.0));
                    lit = shadow_fn(q, ih, i.params.z, radii);
                }
                col = i.fill * box_cov(screen - center, halfSize, i.radii) * (1.0 - clamp(lit, 0.0, 1.0));
            } else {
                float d = sd_rounded(screen - center, halfSize, i.radii);
                float t = clamp((screen.y - i.rect.y) / max(i.rect.w, 1.0), 0.0, 1.0);
                float soft = max(i.params.z, 0.5);
                float bw = i.params.x;
                if (bw > 0.0) {
                    col = border_over(i.fill, mix(i.border, i.uv, t), d, d + bw, soft, bw, i.params.w, any(i.radii != float4(0.0)));
                } else {
                    col = mix(i.fill, i.uv, t) * clamp(0.5 - d / (soft * 2.0), 0.0, 1.0);
                }
            }
        } else {
            bool rotated = i.params.x != 0.0;
            int2 atlasDims = int2(atlas.get_width(), atlas.get_height());
            int2 maxCoord = max(atlasDims - int2(1), int2(0));
            float cov;
            #ifdef RUNE_WINDFOIL
            if (i.radii.w > 0.0) {
                cov = outline_glyph(i.rect, i.radii, i.border, i.params, screen, subpixelGeom, outlines, lcd_cov, i.uv);
            } else if (i.radii.x >= 0.5 && i.uv.z == 0.0 && !rotated) {
                uint layout = uint(floor(i.radii.x + 0.5));
                cov = lcd_mask(i.rect, i.uv, screen, atlas, lcd_cov, layout);
            } else
            #endif
            if (i.uv.z > 0.0 || rotated) {
                float2 p = select(screen, i.p, rotated);
                float2 span = select(i.rect.zw, i.uv.zw, i.uv.z > 0.0);
                float2 local = (p - i.rect.xy) * span / max(i.rect.zw, float2(1e-5)) - float2(0.5);
                int2 uv = int2(i.uv.xy + floor(local));
                float2 f = fract(local);
                float a00 = atlas.read(uint2(clamp(uv, int2(0), maxCoord))).r;
                float a10 = atlas.read(uint2(clamp(uv + int2(1, 0), int2(0), maxCoord))).r;
                float a01 = atlas.read(uint2(clamp(uv + int2(0, 1), int2(0), maxCoord))).r;
                float a11 = atlas.read(uint2(clamp(uv + int2(1, 1), int2(0), maxCoord))).r;
                cov = mix(mix(a00, a10, f.x), mix(a01, a11, f.x), f.y);
            } else {
                int2 texel = clamp(int2(i.uv.xy + floor(screen - i.rect.xy)), int2(0), maxCoord);
                cov = atlas.read(uint2(texel)).r;
            }
            if (i.params.w < 0.0) {
                col = float4(rint(cov * 255.0) / 255.0);
            } else {
                col = i.fill * pow(cov, i.params.w);
            }
        }
        float clip = clip_alpha_stops(screen, i.clip, i.fade, g.flags.zw);\(scopeClip)
        float4 source = col * clip;
        #ifdef RUNE_WINDFOIL
        if (lcd_cov.w > 0.0) {
            lcd_cov.w = clip;
        }
        #endif
        bool flatFill = kind == 0.0 && i.params.x == 0.0 && i.fill.a > 0.0 && i.fill.a < 1.0;
        bool grayMask = kind == 2.0 && i.radii.w == 0.0 && i.radii.x == 0.0
            && i.params.x == 0.0 && i.uv.z == 0.0 && i.params.w >= 0.0;
        if (g.flags.y > 0.5 && g.projection.z == 0.0 && (flatFill || grayMask)) {
            // Match the CPU byte blender after the fragment's coverage and clip are known.
            return rint(saturate(source) * 255.0) / 255.0;
        }
        return source;
    }
    #ifdef RUNE_WINDFOIL
    #ifdef RUNE_DUAL_SOURCE
    struct RuneDualColor {
        float4 color [[color(0), index(0)]];
        float4 blend [[color(0), index(1)]];
    };
    fragment RuneDualColor fs_windfoil(
    #else
    fragment float4 fs_windfoil(
    #endif
        RenderOut i [[stage_in]], constant RenderGlobals &g [[buffer(1)]],
        constant SubpixelGeomUniforms &subpixelGeom [[buffer(2)]],
        texture2d<float> atlas [[texture(0)]], texture2d<float> images [[texture(1)]],
        texture2d<uint> outlines [[texture(2)]]) {
        float4 lcd_cov = float4(0.0);
        float4 c = rune_fragment(i, g, subpixelGeom, atlas, images, outlines, lcd_cov);
        #ifdef RUNE_DUAL_SOURCE
        if (lcd_cov.w == 0.0) { return RuneDualColor{c, float4(c.a)}; }
        float e = i.params.w;
        float3 cov = max(lcd_cov.rgb, float3(0.0));
        float3 w = (e == 1.0) ? cov : select(float3(0.0), pow(max(cov, float3(1.0e-30)), float3(e)), cov > float3(0.0));
        float meanA = (w.r + w.g + w.b) * (1.0 / 3.0);
        float4 fill = i.fill * lcd_cov.w;
        return RuneDualColor{float4(fill.rgb * w, fill.a * meanA), float4(fill.a * w, fill.a * meanA)};
        #else
        return c;
        #endif
    }
    #endif
    """
    }

    internal static func windfoilMSL(dualSource: Bool) -> String {
        let defines = dualSource ? "#define RUNE_WINDFOIL 1\n#define RUNE_DUAL_SOURCE 1\n" : "#define RUNE_WINDFOIL 1\n"
        return defines + outlineMSL + "\n" + shaderMSL
    }

    /// Faithful MSL translation of `backdrop_blur.wgsl`.
    public static let backdropBlurMSL: String = """
    #include <metal_stdlib>
    using namespace metal;

    struct BlurLevel {
        float4 w;
        float4 region;
        float4 map;
        float4 place;
    };

    struct BlurV {
        float4 pos [[position]];
        float2 uv;
    };

    vertex BlurV backdrop_blur_vs(uint vi [[vertex_id]]) {
        float2 p = float2(float((vi << 1u) & 2u), float(vi & 2u));
        BlurV o;
        o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
        o.uv = float2(p.x, 1.0 - p.y);
        return o;
    }

    static inline float4 sample_clamped(texture2d<float> src, sampler smp, float2 uv, constant BlurLevel &u) {
        return src.sample(smp, clamp(uv, u.region.xy, u.region.zw), level(0.0));
    }

    fragment float4 backdrop_blur_down(
        BlurV in [[stage_in]],
        texture2d<float> src [[texture(0)]],
        sampler smp [[sampler(0)]],
        constant BlurLevel &u [[buffer(0)]]
    ) {
        float2 t = 1.0 / float2(float(src.get_width()), float(src.get_height()));
        float2 uv = in.uv * u.map.xy + u.map.zw;
        float4 a = sample_clamped(src, smp, uv + t * float2(-2.0, -2.0), u);
        float4 b = sample_clamped(src, smp, uv + t * float2(0.0, -2.0), u);
        float4 c = sample_clamped(src, smp, uv + t * float2(2.0, -2.0), u);
        float4 d = sample_clamped(src, smp, uv + t * float2(-1.0, -1.0), u);
        float4 e = sample_clamped(src, smp, uv + t * float2(1.0, -1.0), u);
        float4 f = sample_clamped(src, smp, uv + t * float2(-2.0, 0.0), u);
        float4 g = sample_clamped(src, smp, uv, u);
        float4 h = sample_clamped(src, smp, uv + t * float2(2.0, 0.0), u);
        float4 i = sample_clamped(src, smp, uv + t * float2(-1.0, 1.0), u);
        float4 j = sample_clamped(src, smp, uv + t * float2(1.0, 1.0), u);
        float4 k = sample_clamped(src, smp, uv + t * float2(-2.0, 2.0), u);
        float4 l = sample_clamped(src, smp, uv + t * float2(0.0, 2.0), u);
        float4 m = sample_clamped(src, smp, uv + t * float2(2.0, 2.0), u);
        return (d + e + i + j) * 0.125
             + (a + b + g + f) * 0.03125
             + (b + c + h + g) * 0.03125
             + (f + g + l + k) * 0.03125
             + (g + h + m + l) * 0.03125;
    }

    fragment float4 backdrop_blur_up(
        BlurV in [[stage_in]],
        texture2d<float> src [[texture(0)]],
        texture2d<float> fine [[texture(1)]],
        sampler smp [[sampler(0)]],
        constant BlurLevel &u [[buffer(0)]]
    ) {
        float2 t = 1.0 / float2(float(src.get_width()), float(src.get_height()));
        float2 uv = in.uv * u.map.xy + u.map.zw;
        float4 c = sample_clamped(src, smp, uv, u) * 4.0;
        c += (sample_clamped(src, smp, uv + float2(t.x, 0.0), u)
            + sample_clamped(src, smp, uv - float2(t.x, 0.0), u)
            + sample_clamped(src, smp, uv + float2(0.0, t.y), u)
            + sample_clamped(src, smp, uv - float2(0.0, t.y), u)) * 2.0;
        c += sample_clamped(src, smp, uv + t, u)
           + sample_clamped(src, smp, uv - t, u)
           + sample_clamped(src, smp, uv + float2(t.x, -t.y), u)
           + sample_clamped(src, smp, uv + float2(-t.x, t.y), u);
        c /= 16.0;
        float4 f = fine.sample(smp, clamp(uv, u.region.xy, u.region.zw), level(0.0));
        return mix(f, c, u.w.x);
    }
    """

    /// Faithful MSL translation of `clip.wgsl` + `backdrop_composite.wgsl`.
    public static let backdropCompositeMSL: String = """
    #include <metal_stdlib>
    using namespace metal;

    \(vertexClipMSL)
    \(clipMSL)

    struct RenderGlobals {
        float2 viewport;
        float2 pad;
        float4 flags;
        float4 projection;
    };

    struct BlurLevel {
        float4 w;
        float4 region;
        float4 map;
        float4 place;
    };

    struct RenderInstanceIn {
        float4 rect;
        float4 radii;
        float4 fill;
        float4 border;
        float4 params;
        float4 uv;
        float4 clip;
        uint4 fade;
    };

    struct BCompOut {
        float4 pos [[position]];
        float2 origin [[flat]];
        float4 rect [[flat]];
        float4 radii [[flat]];
        float alpha [[flat]];
        float4 clip [[flat]];
        uint4 fade [[flat]];
    };

    vertex BCompOut backdrop_composite_vs(
        uint vi [[vertex_id]],
        uint iid [[instance_id]],
        constant RenderInstanceIn *instances [[buffer(0)]],
        constant RenderGlobals &g [[buffer(1)]]
    ) {
        RenderInstanceIn i = instances[iid];
        float2 corner = float2(float(vi & 1u), float(vi >> 1u));
        float2 lo = i.rect.xy - float2(1.0);
        float2 hi = lo + (i.rect.zw + float2(2.0));
        clip_quad(lo, hi, i.clip);
        float2 p = select(lo, hi, corner > float2(0.5));
        float2 size_px = select(g.viewport, g.projection.zw, g.projection.z > 0.0);
        float2 local = p - g.projection.xy;
        BCompOut o;
        o.pos = float4(local.x / size_px.x * 2.0 - 1.0, 1.0 - local.y / size_px.y * 2.0, 0.0, 1.0);
        o.origin = g.projection.xy;
        o.rect = i.rect;
        o.radii = i.radii;
        o.alpha = i.fill.a;
        o.clip = i.clip;
        o.fade = i.fade;
        return o;
    }

    fragment float4 backdrop_composite_fs(
        BCompOut i [[stage_in]],
        texture2d<float> blurred [[texture(0)]],
        sampler smp [[sampler(0)]],
        constant BlurLevel &u [[buffer(0)]],
        constant RenderGlobals &g [[buffer(1)]]
    ) {
        // Fragment position is the rasterizer's exact pixel centre; interpolated quad coordinates
        // drift by subpixel ULPs on D3D12, leaving top/left edge coverage below 1.0 in Rgba16Float
        // layers and shifting blur pyramid sample UVs.
        float2 screen = i.pos.xy + i.origin;
        float2 halfSize = i.rect.zw * 0.5;
        float d = sd_rounded(screen - (i.rect.xy + halfSize), halfSize, i.radii);
        float cov = clamp(0.5 - d, 0.0, 1.0) * clip_alpha_stops(screen, i.clip, i.fade, g.flags.zw) * i.alpha;
        float4 col = blurred.sample(smp, (screen - u.place.xy) / u.place.zw, level(0.0));
        return col * cov;
    }
    """

    /// Faithful MSL translation of `layer_blur.wgsl` (Gaussian H/V + exact area prefilter + resample).
    public static let layerBlurMSL: String = """
    #include <metal_stdlib>
    using namespace metal;

    constant uint LBLUR_MODE [[function_constant(0)]];
    constant bool LBLUR_ADDITIVE [[function_constant(1)]];

    struct LayerBlurUniforms {
        float4 config;
        float4 mapping;
        float4 taps[128];
    };

    struct LBlurV {
        float4 pos [[position]];
    };

    vertex LBlurV layer_blur_vs(uint v [[vertex_id]]) {
        LBlurV o;
        o.pos = float4(float((v << 1u) & 2u) * 2.0 - 1.0, float(v & 2u) * 2.0 - 1.0, 0.0, 1.0);
        return o;
    }

    static inline float4 bounded_load(int2 p, texture2d<float> source, constant LayerBlurUniforms &u) {
        if (any(p < int2(0)) || any(p >= int2(u.config.xy))) { return float4(0.0); }
        float4 color = source.read(uint2(p));
        return select(color, clamp(color, float4(0.0), float4(1.0)), LBLUR_ADDITIVE);
    }

    static inline float4 sample_zero(float2 p, texture2d<float> source, sampler linearSmp, constant LayerBlurUniforms &u) {
        if (LBLUR_ADDITIVE) {
            float2 q = p - 0.5;
            int2 base = int2(floor(q));
            float2 fraction = fract(q);
            float4 a = bounded_load(base, source, u);
            float4 b = bounded_load(base + int2(1, 0), source, u);
            float4 c = bounded_load(base + int2(0, 1), source, u);
            float4 d = bounded_load(base + int2(1, 1), source, u);
            return mix(mix(a, b, fraction.x), mix(c, d, fraction.x), fraction.y);
        }
        float2 edge = clamp(p + 0.5, float2(0.0), float2(1.0)) * clamp(u.config.xy + 0.5 - p, float2(0.0), float2(1.0));
        float2 dims = float2(float(source.get_width()), float(source.get_height()));
        float2 uv = clamp(p, float2(0.5), u.config.xy - 0.5) / dims;
        return source.sample(linearSmp, uv, level(0.0)) * edge.x * edge.y;
    }

    fragment float4 layer_blur_fs(
        float4 p [[position]],
        texture2d<float> source [[texture(0)]],
        sampler linearSmp [[sampler(0)]],
        constant LayerBlurUniforms &u [[buffer(0)]]
    ) {
        if (LBLUR_MODE == 2u) {
            float2 lo = (p.xy - 0.5) * u.mapping.xy;
            float2 hi = (p.xy + 0.5) * u.mapping.xy;
            float4 sum = float4(0.0);
            int y0 = int(floor(lo.y));
            int y1 = int(ceil(hi.y));
            int x0 = int(floor(lo.x));
            int x1 = int(ceil(hi.x));
            for (int y = y0; y < y1; y++) {
                float wy = max(0.0, min(hi.y, float(y + 1)) - max(lo.y, float(y)));
                for (int x = x0; x < x1; x++) {
                    float wx = max(0.0, min(hi.x, float(x + 1)) - max(lo.x, float(x)));
                    sum += bounded_load(int2(x, y), source, u) * wx * wy;
                }
            }
            return sum / (u.mapping.x * u.mapping.y);
        }
        if (LBLUR_MODE == 3u) {
            return sample_zero(p.xy * u.mapping.xy, source, linearSmp, u);
        }
        float2 axis = select(float2(1.0, 0.0), float2(0.0, 1.0), u.config.z > 0.5);
        float4 color = sample_zero(p.xy, source, linearSmp, u) * u.taps[0].y;
        uint count = uint(u.config.w);
        for (uint tap = 1u; tap < count; tap++) {
            float2 offset = axis * u.taps[tap].x;
            color += (sample_zero(p.xy + offset, source, linearSmp, u) + sample_zero(p.xy - offset, source, linearSmp, u)) * u.taps[tap].y;
        }
        return color;
    }
    """

    /// Faithful MSL translation of `outline.wgsl` (Windfoil closed-form box filter, Slug rays, hinting, LCD RGB).
    public static let outlineMSL: String = """
    #include <metal_stdlib>
    using namespace metal;

    constant float OUTLINE_HINT_REACH = 1.5;
    constant bool OUTLINE_SUBPIXEL [[function_constant(0)]];

    struct SubpixelGeomUniforms {
        float4 red;
        float4 green;
        float4 blue;
        float4 params;
    };

    static inline uint4 outline_texel(uint i, texture2d<uint> outlines) {
        return outlines.read(uint2(i & 1023u, i >> 10u));
    }

    static inline float2 outline_move(uint code) {
        return float2(float(code & 3u) - 1.0, float((code >> 2u) & 3u));
    }

    static inline float outline_hint(float y, float4 a, float4 b, float4 c) {
        if (y < a.y) { return y; }
        if (y <= a.z) { return (y - a.y) * c.x + a.y; }
        if (y <= b.x) { return (y - a.z) * c.y + a.w; }
        if (y <= b.z) { return y + (b.y - b.x); }
        return (y - b.z) * c.z + b.w;
    }

    static inline float outline_inside(float2 a2, float2 a1, float x0, float ta, float tb, float hx) {
        if (tb <= ta) { return 0.0; }
        float tm = 0.5 * (ta + tb);
        float d = 0.5 * (tb - ta);
        float x_mid = (a2.x * tm + a1.x) * tm + x0 + hx;
        float2 dmid = 2.0 * a2 * tm + a1;
        return 2.0 * d * x_mid * dmid.y + (2.0 * d * d * d / 3.0) * (a2.x * dmid.y + 2.0 * a2.y * dmid.x);
    }

    static inline float outline_integrate(float2 q1, float2 q2, float2 q3, float lo, float hi, float hx) {
        float2 a2 = q1 - 2.0 * q2 + q3;
        float2 a1 = 2.0 * (q2 - q1);
        bool y_rising = q3.y >= q1.y;
        bool x_rising = q3.x >= q1.x;
        float4 A2 = a2.yyxx;
        float4 A1 = a1.yyxx;
        float4 V = float4(select(float2(hi, lo), float2(lo, hi), y_rising), -hx, hx);
        bool4 R = bool4(y_rising, y_rising, x_rising, x_rising);
        float4 SG = select(float4(-1.0), float4(1.0), R);
        float4 C = q1.yyxx - V;
        bool4 sat0 = (C * SG) >= float4(0.0);
        bool4 sat1 = ((q3.yyxx - V) * SG) <= float4(0.0);
        float4 disc = max(A1 * A1 - 4.0 * A2 * C, float4(0.0));
        float4 sq = sqrt(disc);
        float4 qq = -0.5 * (A1 + select(-sq, sq, A1 >= float4(0.0)));
        bool4 use_r1 = (A1 < float4(0.0)) == R;
        float4 num = select(C, qq, use_r1);
        float4 den = select(qq, A2, use_r1);
        bool4 valid = den != float4(0.0);
        float4 t_raw = clamp(select(float4(0.0), num / select(float4(1.0), den, valid), valid), float4(0.0), float4(1.0));
        float4 T = select(select(t_raw, float4(1.0), sat1), float4(0.0), sat0);
        if (T.y <= T.x) { return 0.0; }
        float2 tc = clamp(T.zw, T.xx, T.yy);
        float t1 = select(tc.y, tc.x, x_rising);
        float t2 = max(select(tc.x, tc.y, x_rising), t1);
        float acc = outline_inside(a2, a1, q1.x, t1, t2, hx);
        float2 rab = select(float2(T.x, t1), float2(t2, T.y), x_rising);
        float d = max(rab.y - rab.x, 0.0);
        float tm = 0.5 * (rab.x + rab.y);
        acc = acc + d * (2.0 * a2.y * tm + a1.y) * (2.0 * hx);
        return acc;
    }

    static inline float outline_coverage(uint rec, uint hint, float2 local, float scale, float r, float hw, float hx, texture2d<uint> outlines) {
        uint4 head = outline_texel(rec, outlines);
        uint count = head.y;
        float y0 = as_type<float>(head.z);
        float inv_h = as_type<float>(head.w);
        bool hinted = hint != 0u;
        float4 ha = float4(0.0), hb = float4(0.0), hc = float4(0.0);
        if (hinted) {
            ha = as_type<float4>(outline_texel(hint, outlines));
            hb = as_type<float4>(outline_texel(hint + 1u, outlines));
            hc = as_type<float4>(outline_texel(hint + 2u, outlines));
        }
        float reach = select(0.0, OUTLINE_HINT_REACH, hinted);
        uint b0 = 0u, b1 = 0u;
        if (count > 1u) {
            float last = float(count - 1u);
            b0 = uint(clamp(floor(((local.y - hw - 2.0 * r - reach) / scale - y0) * inv_h), 0.0, last));
            b1 = uint(clamp(floor(((local.y + hw + reach) / scale - y0) * inv_h), 0.0, last));
        }
        float acc = 0.0;
        for (uint band = b0; band <= b1; band = band + 1u) {
            float e0 = -3.0e38;
            float e1 = 3.0e38;
            if (count > 1u) {
                e0 = (y0 + float(band) / inv_h) * scale;
                e1 = (y0 + float(band + 1u) / inv_h) * scale;
            }
            uint4 entry = outline_texel(head.x + band, outlines);
            bool sorted = entry.y > 4u;
            for (uint k = 0u; k < entry.y; k = k + 1u) {
                uint4 t0 = outline_texel(entry.x + 2u * k, outlines);
                uint4 t1 = outline_texel(entry.x + 2u * k + 1u, outlines);
                if (as_type<float>(t1.w) * scale + r - local.x <= -hx) {
                    if (sorted) { break; }
                    continue;
                }
                uint code = t1.z;
                float2 oa = outline_move(code & 15u) * r;
                float2 ob = outline_move((code >> 4u) & 15u) * r;
                float2 p0 = as_type<float2>(t0.xy) * scale + oa;
                float2 p1 = as_type<float2>(t0.zw) * scale + oa;
                float2 p2 = as_type<float2>(t1.xy) * scale + ob;
                float wlo = -hw;
                float whi = hw;
                float be0 = e0 + oa.y;
                float be1 = e1 + oa.y;
                if (hinted) {
                    p0.y = outline_hint(p0.y, ha, hb, hc);
                    p1.y = outline_hint(p1.y, ha, hb, hc);
                    p2.y = outline_hint(p2.y, ha, hb, hc);
                    be0 = outline_hint(be0, ha, hb, hc);
                    be1 = outline_hint(be1, ha, hb, hc);
                }
                if ((code & 256u) != 0u) {
                    p1 = (p0 + p2) * 0.5;
                } else {
                    wlo = max(wlo, be0 - local.y);
                    whi = min(whi, be1 - local.y);
                }
                float2 q1 = p0 - local;
                float2 q3 = p2 - local;
                float lo = max(wlo, min(q1.y, q3.y));
                float hi = min(whi, max(q1.y, q3.y));
                if (hi <= lo || max(q1.x, q3.x) <= -hx) { continue; }
                if (min(q1.x, q3.x) >= hx) {
                    acc = acc + 2.0 * hx * (clamp(q3.y, wlo, whi) - clamp(q1.y, wlo, whi));
                    continue;
                }
                acc = acc + outline_integrate(q1, p1 - local, q3, lo, hi, hx);
            }
        }
        return min(abs(acc) / (4.0 * hx * hw), 1.0);
    }

    static inline float outline_root(float p0, float p1, float p2, float c) {
        float a2 = p0 - 2.0 * p1 + p2;
        float a1 = 2.0 * (p1 - p0);
        float a0 = p0 - c;
        if (abs(a2) < 1.0e-6) {
            return clamp(-a0 / select(a1, 1.0e-6, abs(a1) < 1.0e-6), 0.0, 1.0);
        }
        float sq = sqrt(max(a1 * a1 - 4.0 * a2 * a0, 0.0));
        float t0 = (-a1 - sq) / (2.0 * a2);
        float t1 = (-a1 + sq) / (2.0 * a2);
        return clamp(select(t1, t0, t0 >= -1.0e-4 && t0 <= 1.0 + 1.0e-4), 0.0, 1.0);
    }

    static inline float outline_slug(uint rec, uint hint, float2 local, float scale, float r, float hw, texture2d<uint> outlines) {
        uint4 head = outline_texel(rec, outlines);
        uint count = head.y;
        float y0 = as_type<float>(head.z);
        float inv_h = as_type<float>(head.w);
        bool hinted = hint != 0u;
        float4 ha = float4(0.0), hb = float4(0.0), hc = float4(0.0);
        if (hinted) {
            ha = as_type<float4>(outline_texel(hint, outlines));
            hb = as_type<float4>(outline_texel(hint + 1u, outlines));
            hc = as_type<float4>(outline_texel(hint + 2u, outlines));
        }
        float reach = select(0.0, OUTLINE_HINT_REACH, hinted);
        uint b0 = 0u, b1 = 0u;
        if (count > 1u) {
            float last = float(count - 1u);
            b0 = uint(clamp(floor(((local.y - hw - 2.0 * r - reach) / scale - y0) * inv_h), 0.0, last));
            b1 = uint(clamp(floor(((local.y + hw + reach) / scale - y0) * inv_h), 0.0, last));
        }
        float across = 0.0, winding = 0.0, down = 0.0;
        for (uint band = b0; band <= b1; band = band + 1u) {
            float e0 = -3.0e38, e1 = 3.0e38;
            if (count > 1u) {
                e0 = (y0 + float(band) / inv_h) * scale;
                e1 = (y0 + float(band + 1u) / inv_h) * scale;
            }
            uint4 entry = outline_texel(head.x + band, outlines);
            for (uint k = 0u; k < entry.y; k = k + 1u) {
                uint4 t0 = outline_texel(entry.x + 2u * k, outlines);
                uint4 t1 = outline_texel(entry.x + 2u * k + 1u, outlines);
                uint code = t1.z;
                float2 oa = outline_move(code & 15u) * r;
                float2 ob = outline_move((code >> 4u) & 15u) * r;
                float2 p0 = as_type<float2>(t0.xy) * scale + oa;
                float2 p1 = as_type<float2>(t0.zw) * scale + oa;
                float2 p2 = as_type<float2>(t1.xy) * scale + ob;
                float be0 = e0 + oa.y, be1 = e1 + oa.y;
                if (hinted) {
                    p0.y = outline_hint(p0.y, ha, hb, hc);
                    p1.y = outline_hint(p1.y, ha, hb, hc);
                    p2.y = outline_hint(p2.y, ha, hb, hc);
                    be0 = outline_hint(be0, ha, hb, hc);
                    be1 = outline_hint(be1, ha, hb, hc);
                }
                if ((code & 256u) != 0u) {
                    p1 = (p0 + p2) * 0.5;
                    be0 = -3.0e38;
                    be1 = 3.0e38;
                }
                float2 q0 = p0 - local, q1 = p1 - local, q2 = p2 - local;
                float ylo = max(min(q0.y, q2.y), be0 - local.y);
                float yhi = min(max(q0.y, q2.y), be1 - local.y);
                if (q0.y != q2.y && ylo <= 0.0 && 0.0 < yhi) {
                    float t = outline_root(q0.y, q1.y, q2.y, 0.0);
                    float x = mix(mix(q0.x, q1.x, t), mix(q1.x, q2.x, t), t);
                    float s = sign(q2.y - q0.y);
                    across = across + s * clamp(x / (2.0 * hw) + 0.5, 0.0, 1.0);
                    winding = winding + s * select(0.0, 1.0, x > 0.0);
                }
                if (q0.x != q2.x && min(q0.x, q2.x) <= 0.0 && 0.0 < max(q0.x, q2.x)) {
                    float t = outline_root(q0.x, q1.x, q2.x, 0.0);
                    float y = mix(mix(q0.y, q1.y, t), mix(q1.y, q2.y, t), t);
                    if (abs(y) < hw && y >= be0 - local.y && y < be1 - local.y) {
                        down = down - sign(q2.x - q0.x) * (clamp(y / (2.0 * hw) + 0.5, 0.0, 1.0) - select(0.0, 1.0, y > 0.0));
                    }
                }
            }
        }
        return 0.5 * (min(abs(across), 1.0) + min(abs(winding + down), 1.0));
    }

    static inline float outline_fir5(float c_m2, float c_m1, float c_0, float c_p1, float c_p2, uint firMode) {
        if (firMode == 2u) {
            return ((c_m2 + c_p2) + 2.0 * (c_m1 + c_p1) + 3.0 * c_0) / 9.0;
        }
        return (8.0 * (c_m2 + c_p2) + 77.0 * (c_m1 + c_p1) + 86.0 * c_0) / 256.0;
    }

    static inline float outline_fir_sample(uint rec, uint hint, float2 local, float scale, float r, float hw,
                                           bool vertical, uint firMode, texture2d<uint> outlines) {
        float subStep = (2.0 * hw) / 3.0;
        float sub = hw / 3.0;
        float2 axis = vertical ? float2(0.0, -subStep) : float2(subStep, 0.0);
        float hy = vertical ? sub : hw;
        float hx = vertical ? hw : sub;
        float c_m2 = outline_coverage(rec, hint, local - 2.0 * axis, scale, r, hy, hx, outlines);
        float c_m1 = outline_coverage(rec, hint, local - axis, scale, r, hy, hx, outlines);
        float c_0  = outline_coverage(rec, hint, local, scale, r, hy, hx, outlines);
        float c_p1 = outline_coverage(rec, hint, local + axis, scale, r, hy, hx, outlines);
        float c_p2 = outline_coverage(rec, hint, local + 2.0 * axis, scale, r, hy, hx, outlines);
        return outline_fir5(c_m2, c_m1, c_0, c_p1, c_p2, firMode);
    }

    // The three horizontal samples have the same Y extrema and roots. Traverse
    // the band once and solve the horizontal intersections only for cut lanes.
    static inline float2 outline_roots2(float a2, float a1, float start, float end, float2 edge, bool rising) {
        float direction = rising ? 1.0 : -1.0;
        float2 c = float2(start) - edge;
        float2 sq = sqrt(max(float2(a1 * a1) - 4.0 * a2 * c, float2(0.0)));
        float2 q = -0.5 * (float2(a1) + (a1 >= 0.0 ? sq : -sq));
        bool useFirst = (a1 < 0.0) == rising;
        float2 num = useFirst ? q : c;
        float2 den = useFirst ? float2(a2) : q;
        bool2 valid = den != float2(0.0);
        float2 root = clamp(select(float2(0.0), num / select(float2(1.0), den, valid), valid), float2(0.0), float2(1.0));
        bool2 sat0 = c * direction >= float2(0.0);
        bool2 sat1 = (float2(end) - edge) * direction <= float2(0.0);
        return select(select(root, float2(1.0), sat1), float2(0.0), sat0);
    }

    static inline float outline_integrate_x(float x0, float x1, float x2, float a2y, float a1y, float2 ty, float hw) {
        float2 a2 = float2(x0 - 2.0 * x1 + x2, a2y);
        float2 a1 = float2(2.0 * (x1 - x0), a1y);
        bool rising = x2 >= x0;
        float2 tx = outline_roots2(a2.x, a1.x, x0, x2, float2(-hw, hw), rising);
        float2 tc = clamp(tx, ty.xx, ty.yy);
        float t1 = rising ? tc.x : tc.y;
        float t2 = max(rising ? tc.y : tc.x, t1);
        float acc = outline_inside(a2, a1, x0, t1, t2, hw);
        float2 ab = rising ? float2(t2, ty.y) : float2(ty.x, t1);
        float lengthInside = max(ab.y - ab.x, 0.0);
        float tm = 0.5 * (ab.x + ab.y);
        return acc + lengthInside * (2.0 * a2.y * tm + a1.y) * (2.0 * hw);
    }

    static inline float3 outline_horizontal_rgb(uint rec, uint hint, float2 local, float scale, float r, float hw, texture2d<uint> outlines) {
        float third = 2.0 * hw / 3.0;
        float3 xs = float3(local.x - third, local.x, local.x + third);
        uint4 head = outline_texel(rec, outlines);
        uint count = head.y;
        float y0 = as_type<float>(head.z);
        float inv_h = as_type<float>(head.w);
        bool hinted = hint != 0u;
        float4 ha = float4(0.0), hb = float4(0.0), hc = float4(0.0);
        if (hinted) {
            ha = as_type<float4>(outline_texel(hint, outlines));
            hb = as_type<float4>(outline_texel(hint + 1u, outlines));
            hc = as_type<float4>(outline_texel(hint + 2u, outlines));
        }
        float reach = select(0.0, OUTLINE_HINT_REACH, hinted);
        uint b0 = 0u, b1 = 0u;
        if (count > 1u) {
            float last = float(count - 1u);
            b0 = uint(clamp(floor(((local.y - hw - 2.0 * r - reach) / scale - y0) * inv_h), 0.0, last));
            b1 = uint(clamp(floor(((local.y + hw + reach) / scale - y0) * inv_h), 0.0, last));
        }
        float3 acc = float3(0.0);
        for (uint band = b0; band <= b1; band = band + 1u) {
            float e0 = -3.0e38;
            float e1 = 3.0e38;
            if (count > 1u) {
                e0 = (y0 + float(band) / inv_h) * scale;
                e1 = (y0 + float(band + 1u) / inv_h) * scale;
            }
            uint4 entry = outline_texel(head.x + band, outlines);
            bool sorted = entry.y > 4u;
            for (uint k = 0u; k < entry.y; k = k + 1u) {
                uint4 t0 = outline_texel(entry.x + 2u * k, outlines);
                uint4 t1 = outline_texel(entry.x + 2u * k + 1u, outlines);
                if (as_type<float>(t1.w) * scale + r - xs.x <= -hw) {
                    if (sorted) { break; }
                    continue;
                }
                uint code = t1.z;
                float2 oa = outline_move(code & 15u) * r;
                float2 ob = outline_move((code >> 4u) & 15u) * r;
                float2 p0 = as_type<float2>(t0.xy) * scale + oa;
                float2 p1 = as_type<float2>(t0.zw) * scale + oa;
                float2 p2 = as_type<float2>(t1.xy) * scale + ob;
                float wlo = -hw;
                float whi = hw;
                float be0 = e0 + oa.y;
                float be1 = e1 + oa.y;
                if (hinted) {
                    p0.y = outline_hint(p0.y, ha, hb, hc);
                    p1.y = outline_hint(p1.y, ha, hb, hc);
                    p2.y = outline_hint(p2.y, ha, hb, hc);
                    be0 = outline_hint(be0, ha, hb, hc);
                    be1 = outline_hint(be1, ha, hb, hc);
                }
                if ((code & 256u) != 0u) {
                    p1 = (p0 + p2) * 0.5;
                } else {
                    wlo = max(wlo, be0 - local.y);
                    whi = min(whi, be1 - local.y);
                }
                float yStart = p0.y - local.y, yEnd = p2.y - local.y;
                float lo = max(wlo, min(yStart, yEnd));
                float hi = min(whi, max(yStart, yEnd));
                if (hi <= lo) { continue; }
                float3 xStart = float3(p0.x) - xs, xEnd = float3(p2.x) - xs;
                float3 left = min(xStart, xEnd), right = max(xStart, xEnd);
                if (right.x <= -hw) { continue; }
                float full = 2.0 * hw * (clamp(yEnd, wlo, whi) - clamp(yStart, wlo, whi));
                if (left.z >= hw) {
                    acc += float3(full);
                    continue;
                }
                if (left.x >= hw) { acc.x += full; }
                if (left.y >= hw) { acc.y += full; }
                bool cut0 = left.x < hw && right.x > -hw;
                bool cut1 = left.y < hw && right.y > -hw;
                bool cut2 = right.z > -hw;
                if (cut0 || cut1 || cut2) {
                    float midY = p1.y - local.y;
                    float a2y = yStart - 2.0 * midY + yEnd;
                    float a1y = 2.0 * (midY - yStart);
                    bool rising = yEnd >= yStart;
                    float2 ty = outline_roots2(a2y, a1y, yStart, yEnd, rising ? float2(lo, hi) : float2(hi, lo), rising);
                    if (ty.y > ty.x) {
                        float3 midX = float3(p1.x) - xs;
                        if (cut0) { acc.x += outline_integrate_x(xStart.x, midX.x, xEnd.x, a2y, a1y, ty, hw); }
                        if (cut1) { acc.y += outline_integrate_x(xStart.y, midX.y, xEnd.y, a2y, a1y, ty, hw); }
                        if (cut2) { acc.z += outline_integrate_x(xStart.z, midX.z, xEnd.z, a2y, a1y, ty, hw); }
                    }
                }
            }
        }
        return min(abs(acc) / (4.0 * hw * hw), float3(1.0));
    }

    static inline float outline_rgb(uint rec, uint hint, float2 local, float scale, float r, float hw,
                                    uint subpixelLayout, uint firMode, texture2d<uint> outlines, thread float4 &lcd_cov) {
        bool vertical = subpixelLayout == 3u || subpixelLayout == 4u;
        bool bgr = subpixelLayout == 2u || subpixelLayout == 4u;
        float subStep = (2.0 * hw) / 3.0;
        float2 axis = vertical ? float2(0.0, -subStep) : float2(subStep, 0.0);
        float3 spatial;
        if (firMode == 1u || firMode == 2u) {
            float sub = hw / 3.0;
            float hy = vertical ? sub : hw;
            float hx = vertical ? hw : sub;
            float s0 = outline_coverage(rec, hint, local - 3.0 * axis, scale, r, hy, hx, outlines);
            float s1 = outline_coverage(rec, hint, local - 2.0 * axis, scale, r, hy, hx, outlines);
            float s2 = outline_coverage(rec, hint, local - axis, scale, r, hy, hx, outlines);
            float s3 = outline_coverage(rec, hint, local, scale, r, hy, hx, outlines);
            float s4 = outline_coverage(rec, hint, local + axis, scale, r, hy, hx, outlines);
            float s5 = outline_coverage(rec, hint, local + 2.0 * axis, scale, r, hy, hx, outlines);
            float s6 = outline_coverage(rec, hint, local + 3.0 * axis, scale, r, hy, hx, outlines);
            spatial = float3(
                outline_fir5(s0, s1, s2, s3, s4, firMode),
                outline_fir5(s1, s2, s3, s4, s5, firMode),
                outline_fir5(s2, s3, s4, s5, s6, firMode)
            );
        } else if (!vertical) {
            spatial = outline_horizontal_rgb(rec, hint, local, scale, r, hw, outlines);
        } else {
            spatial = float3(
                outline_coverage(rec, hint, local - axis, scale, r, hw, hw, outlines),
                outline_coverage(rec, hint, local, scale, r, hw, hw, outlines),
                outline_coverage(rec, hint, local + axis, scale, r, hw, hw, outlines)
            );
        }
        float3 c = bgr ? spatial.bgr : spatial;
        lcd_cov = float4(c, 1.0);
        return (c.x + c.y + c.z) / 3.0;
    }

    static inline float outline_2d_channel(uint rec, uint hint, float2 local, float scale, float r, float hw,
                                           float4 ch, float strength, bool parityFlip, bool parityFlipY, uint firMode,
                                           texture2d<uint> outlines) {
        float pxStep = 2.0 * hw;
        float ox = ch.x * strength;
        float oy = ch.y * strength;
        if (parityFlip) {
            if (parityFlipY) { oy = -oy; } else { ox = -ox; }
        }
        float2 sampleLocal = local + float2(ox * pxStep, -oy * pxStep);
        float rx = max(ch.z, 0.05) * pxStep;
        float ry = max(ch.w, 0.05) * pxStep;
        // outline_coverage takes (halfY, halfX) = (ry, rx).
        if (firMode == 1u) {
            return 0.55 * outline_coverage(rec, hint, sampleLocal, scale, r, ry * 0.65, rx * 0.65, outlines)
                 + 0.45 * outline_coverage(rec, hint, sampleLocal, scale, r, ry * 1.35, rx * 1.35, outlines);
        }
        if (firMode == 2u) {
            return 0.65 * outline_coverage(rec, hint, sampleLocal, scale, r, ry * 0.70, rx * 0.70, outlines)
                 + 0.35 * outline_coverage(rec, hint, sampleLocal, scale, r, ry * 1.30, rx * 1.30, outlines);
        }
        return outline_coverage(rec, hint, sampleLocal, scale, r, ry, rx, outlines);
    }

    static inline float outline_2d_rgb(uint rec, uint hint, float2 local, float scale, float r, float hw,
                                       float2 screen, uint firMode, SubpixelGeomUniforms geom,
                                       texture2d<uint> outlines, thread float4 &lcd_cov) {
        float strength = clamp(geom.params.x, 0.0, 1.0);
        bool parityFlip = geom.params.y > 0.5 && (((int(floor(screen.x)) + int(floor(screen.y))) & 1) != 0);
        bool parityFlipY = geom.params.z > 0.5;
        float cr = outline_2d_channel(rec, hint, local, scale, r, hw, geom.red, strength, parityFlip, parityFlipY, firMode, outlines);
        float cg = outline_2d_channel(rec, hint, local, scale, r, hw, geom.green, strength, parityFlip, parityFlipY, firMode, outlines);
        float cb = outline_2d_channel(rec, hint, local, scale, r, hw, geom.blue, strength, parityFlip, parityFlipY, firMode, outlines);
        if (OUTLINE_SUBPIXEL) {
            lcd_cov = float4(cr, cg, cb, 1.0);
        }
        return (cr + cg + cb) * (1.0 / 3.0);
    }

    // A native shaping cluster can contain multiple overlapping glyphs. Its resting R8 tile
    // uses the same per-glyph byte rounding and source-over as the native mask compositor.
    static inline float outline_tile(uint rec, float2 p, SubpixelGeomUniforms geom, texture2d<uint> outlines) {
        uint count = min(outline_texel(rec, outlines).x, 64u);
        uint dest = 0u;
        for (uint i = 0u; i < count && dest < 255u; ++i) {
            uint base = rec + 1u + 3u * i;
            uint4 bounds = outline_texel(base, outlines);
            float2 lo = float2(bounds.xy);
            if (any(p < lo) || any(p >= lo + float2(bounds.zw))) { continue; }
            float4 placement = as_type<float4>(outline_texel(base + 1u, outlines));
            uint4 glyph = outline_texel(base + 2u, outlines);
            uint gmode = glyph.z;
            float coverage;
            if (gmode == 10u || gmode == 11u || gmode == 12u) {
                int tileCol = int(floor(p.x));
                int chIdx = tileCol % 3;
                if (chIdx < 0) { chIdx += 3; }
                float logicalX = float((tileCol - chIdx) / 3) + 0.5;
                float2 local2d = float2(logicalX - placement.x / 3.0, placement.y - p.y);
                float4 ch = (chIdx == 0) ? geom.red : ((chIdx == 1) ? geom.green : geom.blue);
                float strength = clamp(geom.params.x, 0.0, 1.0);
                coverage = outline_2d_channel(glyph.x, glyph.y, local2d, placement.z, placement.w, 0.5,
                                              ch, strength, false, false, gmode - 10u, outlines);
            } else {
                bool horiz3 = gmode == 3u || gmode == 5u || gmode == 6u;
                bool vert3 = gmode == 7u || gmode == 8u || gmode == 9u;
                float across = select(1.0, 3.0, horiz3);
                float down = select(1.0, 3.0, vert3);
                float2 local = float2((p.x - placement.x) / across, (placement.y - p.y) / down);
                if (gmode == 1u) {
                    coverage = outline_slug(glyph.x, glyph.y, local, placement.z, placement.w, 0.5, outlines);
                } else if (gmode == 5u || gmode == 6u) {
                    coverage = outline_fir_sample(glyph.x, glyph.y, local, placement.z, placement.w, 0.5, false, gmode == 5u ? 1u : 2u, outlines);
                } else if (gmode == 8u || gmode == 9u) {
                    coverage = outline_fir_sample(glyph.x, glyph.y, local, placement.z, placement.w, 0.5, true, gmode == 8u ? 1u : 2u, outlines);
                } else {
                    coverage = outline_coverage(glyph.x, glyph.y, local, placement.z, placement.w, 0.5, 0.5, outlines);
                }
            }
            uint a = uint(rint(saturate(coverage) * 255.0));
            dest = a + (dest * (255u - a) + 127u) / 255u;
        }
        return float(dest) / 255.0;
    }

    static inline float outline_glyph(float4 rect, float4 radii, float4 border, float4 params, float2 screen,
                                      SubpixelGeomUniforms geom, texture2d<uint> outlines,
                                      thread float4 &lcd_cov, float4 uv = float4(0.0)) {
        float z = radii.w;
        uint rec = uint(border.x);
        uint hint = uint(border.y);
        float hw = 0.5 / z;
        uint mode = uint(border.w + 0.5);
        // Atlas jobs use a negative exponent for grouped tiles. Direct tag 4 is BGR.
        if (mode == 4u && params.w < 0.0) { return outline_tile(rec, screen - radii.xy, geom, outlines); }
        if (mode == 10u || mode == 11u || mode == 12u) {
            float dstOriginX = (params.w < 0.0) ? (rect.x + 1.0) : rect.x;
            int tileCol = int(floor(screen.x - dstOriginX));
            int chIdx = tileCol % 3;
            if (chIdx < 0) { chIdx += 3; }
            float logicalX = float((tileCol - chIdx) / 3) + 0.5;
            float penLogicalX = (radii.x - dstOriginX) / 3.0;
            float2 local2d = float2(logicalX - penLogicalX, radii.y - screen.y) / z;
            float4 ch = (chIdx == 0) ? geom.red : ((chIdx == 1) ? geom.green : geom.blue);
            float strength = clamp(geom.params.x, 0.0, 1.0);
            return outline_2d_channel(rec, hint, local2d, radii.z, border.z, hw, ch, strength, false, false, mode - 10u, outlines);
        }
        bool horiz3 = mode == 3u || mode == 5u || mode == 6u;
        bool vert3 = mode == 7u || mode == 8u || mode == 9u;
        float across = select(1.0, 3.0, horiz3);
        float down = select(1.0, 3.0, vert3);
        float2 local = float2((screen.x - radii.x) / across, (radii.y - screen.y) / down) / z;
        if (mode == 1u) { return outline_slug(rec, hint, local, radii.z, border.z, hw, outlines); }
        if (mode == 2u || mode == 4u) {
            uint subpixelLayout = mode == 4u ? 2u : uint(max(floor(uv.x + 0.5), 0.0));
            uint firMode = uint(max(floor(uv.y + 0.5), 0.0));
            if (subpixelLayout == 5u) {
                return outline_2d_rgb(rec, hint, local, radii.z, border.z, hw, screen, firMode, geom, outlines, lcd_cov);
            }
            if (OUTLINE_SUBPIXEL) {
                return outline_rgb(rec, hint, local, radii.z, border.z, hw, subpixelLayout, firMode, outlines, lcd_cov);
            }
        }
        if (mode == 5u || mode == 6u) {
            return outline_fir_sample(rec, hint, local, radii.z, border.z, hw, false, mode == 5u ? 1u : 2u, outlines);
        }
        if (mode == 8u || mode == 9u) {
            return outline_fir_sample(rec, hint, local, radii.z, border.z, hw, true, mode == 8u ? 1u : 2u, outlines);
        }
        return outline_coverage(rec, hint, local, radii.z, border.z, hw, hw, outlines);
    }

    static inline float outline_glyph(float4 radii, float4 border, float2 screen, texture2d<uint> outlines,
                                      thread float4 &lcd_cov, float4 uv = float4(0.0)) {
        SubpixelGeomUniforms zeroGeom = { float4(0.0), float4(0.0), float4(0.0), float4(0.0) };
        return outline_glyph(float4(0.0), radii, border, float4(0.0), screen, zeroGeom, outlines, lcd_cov, uv);
    }

    static inline float lcd_mask(float4 rect, float4 uv, float2 screen, texture2d<float> atlas,
                                 thread float4 &lcd_cov, uint layout = 1u) {
        bool vertical = layout == 3u || layout == 4u;
        bool bgr = layout == 2u || layout == 4u;
        float2 p = floor(screen - rect.xy);
        int2 origin = int2(uv.xy);
        int2 dims = int2(atlas.get_width(), atlas.get_height());
        int2 maxCoord = max(dims - int2(1), int2(0));
        int2 logical = max(int2(ceil(rect.zw)), int2(1));
        int2 tileSpan = vertical ? int2(logical.x, logical.y * 3) : int2(logical.x * 3, logical.y);
        int2 lo = clamp(origin, int2(0), maxCoord);
        int2 hi = clamp(origin + tileSpan - int2(1), lo, maxCoord);
        int2 t = vertical ? (origin + int2(int(p.x), int(p.y) * 3)) : (origin + int2(int(p.x) * 3, int(p.y)));
        int2 texStep = vertical ? int2(0, 1) : int2(1, 0);
        float3 spatial = float3(
            atlas.read(uint2(clamp(t, lo, hi))).r,
            atlas.read(uint2(clamp(t + texStep, lo, hi))).r,
            atlas.read(uint2(clamp(t + 2 * texStep, lo, hi))).r
        );
        float3 c = bgr ? spatial.bgr : spatial;
        lcd_cov = float4(c, 1.0);
        return (c.x + c.y + c.z) / 3.0;
    }
    """

    /// Fullscreen non-blending scissor-clipped clear shader (`crates/rune/src/render/damaged.rs::CLEAR_WGSL`, `#3081`)
    /// so transparent surfaces (`clear == [0, 0, 0, 0]`, e.g. overlays) and opaque surfaces can clear
    /// damaged rectangles in the retained frame without blending over prior pixels.
    public static let damageClearMSL = """
    #include <metal_stdlib>
    using namespace metal;

    vertex float4 damage_clear_vs(uint vid [[vertex_id]]) {
        constexpr float2 pts[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
        return float4(pts[vid], 0.0, 1.0);
    }

    fragment float4 damage_clear_fs(constant float4 &color [[buffer(0)]]) {
        return color;
    }
    """

    /// Fullscreen blit shader copying the retained damage texture into swapchain drawables that
    /// lack `COPY_DST` / blit usage (`crates/rune/src/render/damaged.rs::BLIT_WGSL`).
    public static let damageBlitMSL = """
    #include <metal_stdlib>
    using namespace metal;

    struct DamageBlitOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex DamageBlitOut damage_blit_vs(uint vid [[vertex_id]]) {
        constexpr float2 pts[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
        float2 p = pts[vid];
        DamageBlitOut out;
        out.position = float4(p, 0.0, 1.0);
        out.uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
        return out;
    }

    fragment float4 damage_blit_fs(
        DamageBlitOut in [[stage_in]],
        texture2d<float> src [[texture(0)]],
        sampler samp [[sampler(0)]]
    ) {
        return src.sample(samp, in.uv);
    }
    """
}

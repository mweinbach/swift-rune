// Production 128-byte paint stream. Fragment equations match RenderShaders.shaderMSL.
#ifdef GL_ES
precision highp sampler2D;
#endif
uniform vec2 uViewport;
uniform vec2 uOrigin;
uniform vec4 uPoseProjection;
#ifdef RUNE_OUTLINES
uniform int uAtlasFill;
#endif
uniform int uSRGBBlend;
uniform int uInLayer;
uniform vec2 uFadeStops;
#ifdef RUNE_INLINE_CUTOUT
uniform vec4 uCutout[7];
float cutout_coverage(vec2 p, vec4 h) {
    if (h.w <= 0.0) return 1.0;
    return clamp((length(p - h.xy) - (h.z + h.w) * 0.5) / max(h.w - h.z, 1.0) + 0.5, 0.0, 1.0);
}
#endif
uniform sampler2D uGlyphAtlas;
uniform sampler2D uImageAtlas;
// 0 = automatic sRGB decode, 1 = native linear page, 2 = original RGBA bytes.
#define RUNE_PLAIN_IMAGE_PAGES
uniform int uImageLinear;
// Logical dimensions of folded glyph/image pages. The native default is zero.
uniform ivec4 uFoldedAtlas;
in vec2 vPoint;
flat in vec4 vRect;
flat in vec4 vRadii;
flat in vec4 vFill;
flat in vec4 vBorder;
flat in vec4 vParams;
flat in vec4 vUV;
flat in vec4 vClip;
flat in uvec4 vFade;
#ifdef RUNE_OUTLINE_LCD
layout(location = 0, index = 0) out vec4 outColor;
layout(location = 0, index = 1) out vec4 outBlend;
#else
out vec4 outColor;
#endif

// Rune clip begin. Keep this block identical in Rune and RuneFX.
const float CONTINUOUS_K = 1.52866483;

float sd_continuous(vec2 p, vec2 halfSize, float r) {
    float e = CONTINUOUS_K * r;
    vec2 q = halfSize - abs(p);
    vec2 v = vec2(e) - q;
    if (v.x <= 0.0 || v.y <= 0.0) { return max(-q.x, -q.y); }
    float u = atan(v.y, v.x) * (4.0 / 3.14159265) - 1.0;
    float u2 = u * u;
    return length(v) - e * (1.14602295 + u2 * (-0.37573161 + u2 * (0.30796609 - 0.07724354 * u2)));
}

float sd_rounded(vec2 p, vec2 halfSize, vec4 radii) {
    float r = radii.x;
    if (p.x > 0.0) {
        r = (p.y > 0.0 ? radii.z : radii.y);
    } else {
        r = (p.y > 0.0 ? radii.w : radii.x);
    }
    if (r < 0.0) {
        return sd_continuous(p, halfSize, min(-r, min(halfSize.x, halfSize.y)));
    }
    r = min(r, min(halfSize.x, halfSize.y));
    vec2 q = abs(p) - halfSize + vec2(r);
    return min(max(q.x, q.y), 0.0) + length(max(q, vec2(0.0))) - r;
}

float sd_slanted(vec2 p, vec2 halfSize, vec4 corners, float tangent) {
    if (halfSize.y <= 0.0 || tangent == 0.0 || isnan(tangent) || isinf(tangent)) {
        return sd_rounded(p, halfSize, corners);
    }
    float limit = halfSize.x / halfSize.y;
    float t = clamp(tangent, -limit, limit);
    float inv = inversesqrt(1.0 + t*t);
    float x = max(0.0, halfSize.x - abs(t)*halfSize.y);
    return sd_rounded(vec2((p.x + t*p.y)*inv, p.y), vec2(x*inv, halfSize.y), corners);
}

float clip_ramp(float d, float fade) {
    if (fade == 0.0) {
        return clamp(d + 0.5, 0.0, 1.0);
    }
    float x = clamp(d / abs(fade), 0.0, 1.0);
    if (fade < 0.0) {
        return x;
    }
    return x * x * (3.0 - 2.0 * x);
}

float ramp_stops(float d, float fade, vec4 ts, vec4 ys) {
    if (fade == 0.0) {
        return clamp(d + 0.5, 0.0, 1.0);
    }
    float w = abs(fade);
    if (d >= w) { return 1.0; }
    if (d <= 0.0) { return 0.0; }
    float x = d / w;
    float px = 0.0;
    float py = 0.0;
    for (int k = 0; k < 4; ++k) {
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

vec4 unpack_clip_radii(uint w) {
    if (w == 0u) { return vec4(0.0); }
    if ((w & 0x60000000u) != 0x60000000u) {
        return vec4(uintBitsToFloat(w));
    }
    float step = ((w & 0x10000000u) != 0u ? 2.0 : 0.5);
    float sgn = ((w & 0x80000000u) != 0u ? -1.0 : 1.0);
    return vec4(
        float(w & 0x7fu),
        float((w >> 7u) & 0x7fu),
        float((w >> 14u) & 0x7fu),
        float((w >> 21u) & 0x7fu)
    ) * (step * sgn);
}

// Pure-u32 IEEE-754 binary16 decoder matching clip.wgsl (works on GLSL 3.30 and GLSL ES 3.00).
float unpack_f16(uint h) {
    uint s = (h & 0x8000u) << 16u;
    uint e = (h >> 10u) & 0x1Fu;
    uint m = h & 0x03FFu;
    uint sub = s | floatBitsToUint(float(m) * (1.0 / 16777216.0));
    uint norm = s | ((e + 112u) << 23u) | (m << 13u);
    uint inf_nan = s | 0x7F800000u | (m << 13u) | (m != 0u ? 0x00400000u : 0u);
    uint bits = (e == 0u) ? sub : ((e == 31u) ? inf_nan : norm);
    return uintBitsToFloat(bits);
}

vec2 unpack_f16x2(uint packedBits) {
    return vec2(unpack_f16(packedBits & 0xFFFFu), unpack_f16(packedBits >> 16u));
}

float clip_alpha_stops(vec2 p, vec4 bounds, uvec4 packedFade, vec2 stops) {
    if (!(bounds.z > bounds.x && bounds.w > bounds.y)) return 0.0;
    vec4 widths = vec4(0.0);
    if ((packedFade.x | packedFade.y) != 0u) {
        widths = vec4(unpack_f16x2(packedFade.x), unpack_f16x2(packedFade.y));
    }
    vec4 distances = vec4(p - bounds.xy, bounds.zw - p);
    float alpha = 1.0;
    if (packedFade.z == 0u) {
        alpha = clip_ramp(distances.x, widths.x)
              * clip_ramp(distances.y, widths.y)
              * clip_ramp(distances.z, widths.z)
              * clip_ramp(distances.w, widths.w);
    } else if ((packedFade.z & 0x80808080u) == 0u) {
        for (int edge = 0; edge < 4; ++edge) {
            uint off_u = (packedFade.z >> uint(8 * edge)) & 0x7Fu;
            float value;
            if (off_u >= 127u) {
                value = clip_ramp(distances[edge], 0.0);
            } else if (off_u > 0u) {
                float offset = float(off_u) * (1.0 / 127.0);
                value = min(clip_ramp(distances[edge], 0.0),
                            clip_ramp(distances[edge] + offset * abs(widths[edge]), widths[edge]));
            } else {
                value = clip_ramp(distances[edge], widths[edge]);
            }
            alpha *= value;
        }
    } else {
        uint lo = uint(stops.x + 0.5);
        uint hi = uint(stops.y + 0.5);
        vec4 ts = vec4(
            float(lo & 0xFFu),
            float((lo >> 16u) & 0xFFu),
            float((hi >> 8u) & 0xFFu),
            200.0
        ) * (1.0 / 200.0);
        vec4 ys = vec4(
            float((lo >> 8u) & 0xFFu),
            float(hi & 0xFFu),
            float((hi >> 16u) & 0xFFu),
            200.0
        ) * (1.0 / 200.0);
        for (int edge = 0; edge < 4; ++edge) {
            uint raw_off = (packedFade.z >> uint(8 * edge)) & 0xFFu;
            bool is_stops = (raw_off & 0x80u) != 0u;
            uint off_u = raw_off & 0x7Fu;
            float value;
            if (off_u >= 127u) {
                value = clip_ramp(distances[edge], 0.0);
            } else if (off_u > 0u) {
                float shifted = distances[edge] + (float(off_u) * (1.0 / 127.0)) * abs(widths[edge]);
                float r = is_stops ? ramp_stops(shifted, widths[edge], ts, ys) : clip_ramp(shifted, widths[edge]);
                value = min(clip_ramp(distances[edge], 0.0), r);
            } else if (is_stops) {
                value = ramp_stops(distances[edge], widths[edge], ts, ys);
            } else {
                value = clip_ramp(distances[edge], widths[edge]);
            }
            alpha *= value;
        }
    }
    if (packedFade.w != 0u) {
        vec2 halfSize = (bounds.zw - bounds.xy) * 0.5;
        alpha *= clamp(0.5 - sd_rounded(p - bounds.xy - halfSize, halfSize,
                                       unpack_clip_radii(packedFade.w)), 0.0, 1.0);
    }
    return alpha;
}

float clip_alpha(vec2 p, vec4 bounds, uvec4 packedFade) {
    return clip_alpha_stops(p, bounds, packedFade, vec2(0.0));
}
// Rune clip end.

float gaussian(float x, float sigma) {
    return exp(-(x * x) / (2.0 * sigma * sigma)) / (sqrt(2.0 * 3.14159265) * sigma);
}

vec2 erf2(vec2 x) {
    vec2 s = sign(x);
    vec2 a = abs(x);
    vec2 r = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
    r = r * r;
    return s - s / (r * r);
}

float shadow_x(float x, float y, float sigma, vec4 radii, vec2 halfSize) {
    vec2 corner = (y > 0.0 ? radii.wz : radii.xy);
    vec2 delta = min(vec2(halfSize.y) - corner - vec2(abs(y)), vec2(0.0));
    vec2 curved = vec2(halfSize.x) - corner + sqrt(max(vec2(0.0), corner * corner - delta * delta));
    vec2 integral = 0.5 + 0.5 * erf2((x + vec2(-curved.y, curved.x)) * (sqrt(0.5) / sigma));
    return integral.y - integral.x;
}

const float SHADOW_INSIDE = 0.99863125;

float shadow_fn(vec2 p, vec2 halfSize, float sigma, vec4 radii) {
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

float segment_fn(vec2 p, vec2 a, vec2 b, float hw, bool roundCap) {
    vec2 ba = b - a;
    float len = length(ba);
    if (len < 1e-4) {
        if (!roundCap) { return 0.0; }
        float eff_hw = max(hw, 0.5);
        return min(2.0 * hw, 1.0) * clamp(0.5 - (length(p - a) - eff_hw), 0.0, 1.0);
    }
    vec2 u = ba / len;
    vec2 q = p - a;
    float along = dot(q, u);
    float perp = abs(q.x * u.y - q.y * u.x);
    float eff_hw = max(hw, 0.5);
    float weight = min(2.0 * hw, 1.0);
    if (roundCap) {
        float clamped = clamp(along, 0.0, len);
        return weight * clamp(0.5 - (length(q - u * clamped) - eff_hw), 0.0, 1.0);
    } else {
        vec2 edge = vec2(abs(along - len * 0.5) - len * 0.5, perp - eff_hw);
        float d = min(max(edge.x, edge.y), 0.0) + length(max(edge, vec2(0.0)));
        return weight * clamp(0.5 - d, 0.0, 1.0);
    }
}

float edge_fn(vec2 p, vec2 a, vec2 b, vec2 c) {
    vec2 e = b - a;
    float l = max(length(e), 1e-6);
    vec2 n = vec2(-e.y, e.x) / l;
    float s = (dot(c - a, n) >= 0.0 ? 1.0 : -1.0);
    return dot(p - a, n) * s;
}

bool owns_fn(vec2 p, vec2 a, vec2 b, vec2 c) {
    bool swapped = a.x > b.x || (a.x == b.x && a.y > b.y);
    vec2 lo = (swapped ? b : a);
    vec2 hi = (swapped ? a : b);
    vec2 e = hi - lo;
    float side = e.x * (c.y - lo.y) - e.y * (c.x - lo.x);
    float v = e.x * (p.y - lo.y) - e.y * (p.x - lo.x);
    if (side > 0.0) {
        return v >= 0.0;
    }
    return v < 0.0;
}

float soft_fn(vec2 p, vec2 a, vec2 b, vec2 c) {
    float d = edge_fn(p, a, b, c);
    vec2 e = b - a;
    float t = dot(p - a, e) / max(dot(e, e), 1e-6);
    if (t < 0.0 || t > 1.0) {
        return (d >= 0.0 ? 1.0 : 0.0);
    }
    return clamp(d + 0.5, 0.0, 1.0);
}

float triangle_fn(vec2 p, vec2 a, vec2 b, vec2 c, uint aa) {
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

vec4 srgb_encode(vec4 c) {
    if (c.a <= 0.0) { return vec4(0.0); }
    vec3 u = clamp(c.rgb / c.a, vec3(0.0), vec3(1.0));
    vec3 enc = mix(pow(u, vec3(1.0 / 2.4)) * 1.055 - 0.055, u * 12.92, lessThanEqual(u, vec3(0.0031308)));
    return vec4(enc * c.a, c.a);
}

ivec2 folded_texel(ivec2 t, int logicalWidth, int stride) {
    int index = t.y * logicalWidth + t.x;
    return ivec2(index % stride, index / stride);
}

float glyph_texel(ivec2 t) {
    if (uFoldedAtlas.x > 0) {
        if (any(lessThan(t, ivec2(0))) || any(greaterThanEqual(t, uFoldedAtlas.xy))) return 0.0;
        t = folded_texel(t, uFoldedAtlas.x, textureSize(uGlyphAtlas, 0).x);
    }
    return texelFetch(uGlyphAtlas, t, 0).r;
}

vec3 image_linear_srgb(vec3 c, uint flags) {
    if ((flags & 40u) == 8u) {
        return vec3(1.2249402 * c.r - 0.22494018 * c.g,
            -0.042056955 * c.r + 1.042057 * c.g,
            -0.019637555 * c.r - 0.07863605 * c.g + 1.0982736 * c.b);
    }
    if ((flags & 32u) != 0u) {
        return vec3(1.660491 * c.r - 0.5876411 * c.g - 0.07284986 * c.b,
            -0.12455048 * c.r + 1.1328999 * c.g - 0.008349422 * c.b,
            -0.018150764 * c.r - 0.1005789 * c.g + 1.1187297 * c.b);
    }
    return c;
}

vec4 image_texel(ivec2 t, bool premultiplied, uint flags) {
    if (uFoldedAtlas.z > 0) {
        t = folded_texel(t, uFoldedAtlas.z, textureSize(uImageAtlas, 0).x);
    }
    vec4 c = texelFetch(uImageAtlas, t, 0);
    if (uImageLinear == 2 && (flags & 16u) == 0u) {
        // Filtering in sRGB needs the original bytes. Only translucent,
        // premultiplied texels require a decode and re-premultiplication.
        if (uSRGBBlend != 0 && (flags & 40u) == 0u) {
            if (!premultiplied) return vec4(c.rgb * c.a, c.a);
            if (c.a <= 0.0) return vec4(0.0);
            if (c.a >= 1.0) return c;
        }
        c.rgb = mix(pow((c.rgb + 0.055) / 1.055, vec3(2.4)), c.rgb / 12.92,
                    lessThanEqual(c.rgb, vec3(0.04045)));
    } else if ((flags & 16u) != 0u && uImageLinear == 0) {
        c.rgb = srgb_encode(vec4(c.rgb, 1.0)).rgb;
    }
    if (uSRGBBlend != 0) {
        if (c.a <= 0.0) { return vec4(0.0); }
        vec3 lin = (premultiplied ? c.rgb / c.a : c.rgb);
        return vec4(srgb_encode(vec4(image_linear_srgb(lin, flags), 1.0)).rgb * c.a, c.a);
    }
    if (premultiplied) { return c; }
    return vec4(c.rgb * c.a, c.a);
}

int wrap_texel(int k, int n, uint mode) {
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

vec2 ring_arc(vec2 p, vec2 size, vec4 radii, float bw) {
    float h = bw * 0.5;
    vec2 halfSize = size * 0.5;
    vec4 rc = max(min(abs(radii), vec4(min(halfSize.x, halfSize.y))) - vec4(h), vec4(0.0));
    vec4 e = rc + vec4(h);
    vec4 arc = rc * 1.5707964;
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
            vec2 v = p - (size - vec2(e.z));
            if (v.x > 0.0 && v.y > 0.0) { s = s_br + atan(v.y, v.x) * rc.z; }
            else { s = (size.x - p.x < size.y - p.y ? right : bottom); }
        } else {
            vec2 v = p - vec2(size.x - e.y, e.y);
            if (v.x > 0.0 && v.y < 0.0) { s = s_tr + atan(v.x, -v.y) * rc.y; }
            else { s = (size.x - p.x < p.y ? right : top); }
        }
    } else if (p.y > halfSize.y) {
        vec2 v = p - vec2(e.w, size.y - e.w);
        if (v.x < 0.0 && v.y > 0.0) { s = s_bl + atan(-v.x, v.y) * rc.w; }
        else { s = (p.x < size.y - p.y ? left : bottom); }
    } else {
        vec2 v = p - vec2(e.x);
        if (v.x < 0.0 && v.y < 0.0) { s = s_tl + atan(-v.y, -v.x) * rc.x; }
        else { s = (p.x < p.y ? left : top); }
    }
    return vec2(s, s_tl + arc.x);
}

// Analytic coverage for a dotted, dashed or wavy text line.
float deco_line_cov(vec2 local, vec2 size, float thickness, vec4 pattern) {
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
        float d = length(vec2(dx, y_mid)) - r;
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
    float dist = length(vec2(t - u, amp * sin(k * t) - y));
    return clamp(0.5 - (dist - r), 0.0, 1.0) * weight * hx;
}

float dash_cov(float s, float total, vec3 d) {
    float nominal = d.x + d.y;
    float k = max(total, 0.001) / (max(floor(total / nominal + 0.5), 1.0) * nominal);
    float period = nominal * k;
    float dash = d.x * k;
    float a = s + d.z * k - dash * 0.5;
    float m = a - period * floor(a / period + 0.5);
    return clamp(dash * 0.5 - abs(m) + 0.5, 0.0, 1.0);
}

vec4 border_over(vec4 fill, vec4 edge, float d, float inner_d, float soft, float bw, float opacity, bool shrink) {
    float cov = clamp(0.5 - d / (soft * 2.0), 0.0, 1.0);
    float ring = max(cov - clamp(0.5 - inner_d / (soft * 2.0), 0.0, 1.0), 0.0);
    float hide = clamp(edge.a / clamp(opacity, 1e-6, 1.0), 0.0, 1.0);
    float under = clamp(0.5 - (d + (shrink && hide > 0.999 ? bw * 0.5 : 0.0)) / (soft * 2.0), 0.0, 1.0);
    return edge * ring + fill * (under * (1.0 - hide * ring));
}

float box_cov(vec2 p, vec2 halfSize, vec4 radii) {
    float r = radii.x;
    if (p.x > 0.0) {
        r = (p.y > 0.0 ? radii.z : radii.y);
    } else {
        r = (p.y > 0.0 ? radii.w : radii.x);
    }
    if (r == 0.0) {
        vec2 e = clamp(min(halfSize, p + vec2(0.5)) - max(-halfSize, p - vec2(0.5)), vec2(0.0), vec2(1.0));
        return e.x * e.y;
    }
    return clamp(0.5 - sd_rounded(p, halfSize, radii), 0.0, 1.0);
}

#ifdef RUNE_BLUR_ATLAS
// Work and composite quads share Rune's eight-slot instance stride. Keep
// bilinear taps inside each tile, with analytical zero outside its edges.
vec4 atlasRead(vec2 local, vec4 src) {
    vec2 edge = clamp(local + 0.5, 0.0, 1.0) * clamp(src.zw + 0.5 - local, 0.0, 1.0);
    vec2 sampleAt = src.xy + clamp(local, vec2(0.5), src.zw - 0.5);
    vec2 uv = sampleAt / vec2(textureSize(uImageAtlas, 0));
    return textureLod(uImageAtlas, vec2(uv.x, 1.0 - uv.y), 0.0) * (edge.x * edge.y);
}
vec4 atlasRow(vec2 p) {
    vec4 c = atlasRead(p, vUV) * vParams.z;
    vec2 a = vec2(vBorder.x, 0.0);
    c += (atlasRead(p + a, vUV) + atlasRead(p - a, vUV)) * vBorder.y;
    if (vBorder.w > 0.0) {
        vec2 b = vec2(vBorder.z, 0.0);
        c += (atlasRead(p + b, vUV) + atlasRead(p - b, vUV)) * vBorder.w;
    }
    return c;
}
vec4 atlasComposite(vec2 p, vec2 screen) {
    vec4 c;
    if (vParams.z > 0.0) {
        c = atlasRow(p) * vParams.z;
        vec2 a = vec2(0.0, vBorder.x);
        c += (atlasRow(p + a) + atlasRow(p - a)) * vBorder.y;
        if (vBorder.w > 0.0) {
            vec2 b = vec2(0.0, vBorder.z);
            c += (atlasRow(p + b) + atlasRow(p - b)) * vBorder.w;
        }
    } else {
        ivec2 pixel = ivec2(floor(p) + vUV.xy);
        pixel.y = textureSize(uImageAtlas, 0).y - 1 - pixel.y;
        c = texelFetch(uImageAtlas, pixel, 0);
    }
    float mask = clip_alpha_stops(screen, vClip, vFade, uFadeStops);
    if (vRadii.w > 0.0) {
        float mid = (vRadii.z + vRadii.w) * 0.5;
        mask *= clamp((length(screen - vRadii.xy) - mid) / max(vRadii.w - vRadii.z, 1.0) + 0.5, 0.0, 1.0);
    }
    return c * (vFill.a * mask);
}
vec4 atlasAxis(vec2 p, vec2 axis) {
    vec4 c = atlasRead(p, vRadii);
    if (vParams.w < 0.0) {
        c *= vFill.y;
        int radius = min(48, int(vFill.z + 0.5));
        for (int i = 1; i <= radius; i += 2) {
            float x = float(i);
            float a = exp(x * x * vFill.x);
            float b = i < radius ? exp((x + 1.0) * (x + 1.0) * vFill.x) : 0.0;
            if (a + b > 0.0) {
                vec2 d = axis * (x + b / (a + b));
                c += (atlasRead(p + d, vRadii) + atlasRead(p - d, vRadii)) * ((a + b) * vFill.y);
            }
        }
        return c;
    }
    c *= vFill.x;
    vec2 taps[5] = vec2[5](vFill.yz, vec2(vFill.w, vBorder.x), vBorder.yz,
                           vec2(vBorder.w, vParams.x), vParams.yz);
    for (int i = 0; i < 5; ++i) {
        if (float(i) >= vParams.w) break;
        vec2 d = axis * taps[i].x;
        c += (atlasRead(p + d, vRadii) + atlasRead(p - d, vRadii)) * taps[i].y;
    }
    return c;
}
void main() {
    vec2 screen = vec2(gl_FragCoord.x, uViewport.y - gl_FragCoord.y) + uOrigin;
    vec2 p = screen - vRect.xy;
    if (any(lessThan(p, vec2(0))) || any(greaterThanEqual(p, vRect.zw))) discard;
    if (uInLayer == 4) {
        outColor = atlasComposite(p, screen);
    } else if (uInLayer == 2) {
        vec2 scale = vRadii.zw / vRect.zw;
        vec2 lo = (p - 0.5) * scale, hi = (p + 0.5) * scale;
        ivec2 end = min(ivec2(vRadii.zw), ivec2(ceil(hi)));
        vec4 color = vec4(0.0);
        for (int y = max(0, int(floor(lo.y))); y < end.y; ++y) {
            float wy = min(hi.y, float(y + 1)) - max(lo.y, float(y));
            for (int x = max(0, int(floor(lo.x))); x < end.x; ++x) {
                float wx = min(hi.x, float(x + 1)) - max(lo.x, float(x));
                ivec2 pixel = ivec2(vRadii.xy) + ivec2(x, y);
                pixel.y = textureSize(uImageAtlas, 0).y - 1 - pixel.y;
                color += texelFetch(uImageAtlas, pixel, 0) * (wx * wy);
            }
        }
        outColor = color / (scale.x * scale.y);
    } else if (uInLayer == 3) {
        outColor = atlasRead(p * (vRadii.zw / vRect.zw), vRadii);
    } else {
        outColor = atlasAxis(p, uInLayer == 0 ? vec2(1, 0) : vec2(0, 1));
    }
}
#else
void main() {
#ifdef RUNE_INLINE_CUTOUT
    float kind = vParams.y == 7.0 ? 7.0 : 0.0;
#else
    float kind = vParams.y;
#endif
#if defined(RUNE_OUTLINES) || defined(RUNE_ATLAS_LCD)
    vec4 lcdCoverage = vec4(0.0);
#endif
    if (kind > 11.5) discard;
    vec2 halfSize = vRect.zw * 0.5;
    vec2 center = vRect.xy + halfSize;
    vec4 col = vec4(0.0);
    // Fragment position is the rasterizer's exact pixel centre; interpolated `vPoint` drifts by
    // subpixel ULPs on some drivers. Only rotated glyphs need interpolated `vPoint`.
    vec2 screen = vec2(gl_FragCoord.x, uViewport.y - gl_FragCoord.y) + uOrigin + uPoseProjection.xy;

#ifdef RUNE_OUTLINES
    if (uAtlasFill != 0) screen.y = gl_FragCoord.y;
#endif
    if (kind < 0.5) {
        bool slanted = vUV.z == 0.0 && vUV.w < 0.0;
        float d = slanted ? sd_slanted(screen - center, halfSize, vRadii, vUV.x)
                          : sd_rounded(screen - center, halfSize, vRadii);
        float soft = max(vParams.z, 0.5);
        float bw = vParams.x;
        if (bw > 0.0) {
            vec4 w = vUV;
            bool sides = !slanted && w.z >= 0.0 && any(notEqual(w, vec4(0.0)));
            float inner_d = d + bw;
            if (sides) {
                vec2 ih = max(halfSize - vec2(w.y + w.w, w.x + w.z) * 0.5, vec2(0.0));
                vec2 ic = center + vec2(w.w - w.y, w.x - w.z) * 0.5;
                vec4 cut = vec4(max(w.x, w.w), max(w.x, w.y), max(w.z, w.y), max(w.z, w.w));
                inner_d = sd_rounded(screen - ic, ih, sign(vRadii) * max(abs(vRadii) - cut, vec4(0.0)));
            }
            col = border_over(vFill, vBorder, d, inner_d, soft, bw, vParams.w, !sides && (slanted || any(notEqual(vRadii, vec4(0.0)))));
        } else {
            col = vFill * clamp(0.5 - d / (soft * 2.0), 0.0, 1.0);
        }
    } else if (kind < 1.5) {
        float sigma = max(vParams.z, 0.01);
        vec4 radii = min(abs(vUV.z > 0.0 ? vRadii.xxxx : vRadii), vec4(min(halfSize.x, halfSize.y)));
        col = vFill * shadow_fn(screen - center, halfSize, sigma, radii);
        if (vUV.z > 0.0) {
            vec2 hole = vUV.zw * 0.5;
            col = col * clamp(0.5 + sd_rounded(screen - (vRect.xy + vUV.xy + hole), hole, vec4(vRadii.w)), 0.0, 1.0);
        }
    } else if (kind > 6.5) {
        float d = kind > 10.5 && vUV.z == 0.0 ? sd_slanted(screen - center, halfSize, vRadii, vUV.w)
                                               : sd_rounded(screen - center, halfSize, vRadii);
        if (kind > 10.5) {
            float soft = max(vParams.z, 0.5);
            float cov = clamp(0.5 - d / (soft * 2.0), 0.0, 1.0);
            float t0_raw = vParams.x;
            float t1_raw = vParams.w;
            bool lower_open = t0_raw >= 1.5;
            bool upper_open = t1_raw >= 1.5;
            float t0 = (lower_open ? t0_raw - 2.0 : t0_raw);
            float t1 = (upper_open ? t1_raw - 2.0 : t1_raw);
            float t;
            if (vUV.z > 0.0) {
                t = length((screen - vRect.xy - vUV.xy) / vUV.zw);
            } else if (vUV.z < 0.0) {
                // Conic: uv = [cx, cy, -1, from_angle], CSS angle (0 at 12 o'clock, clockwise).
                vec2 q = screen - vRect.xy - vUV.xy;
                float horiz = (q.x < 0.0 ? -1.57079633 : 1.57079633);
                float raw_a = (q.y == 0.0 ? (q.x == 0.0 ? 0.0 : horiz) : atan(q.x, -q.y));
                float turn = (raw_a - vUV.w) * 0.159154943;
                t = turn - floor(turn);
            } else {
                t = 0.5 + dot(screen - center, vUV.xy);
            }
            if ((lower_open && t < t0) || (upper_open && t >= t1)) {
                col = vec4(0.0);
            } else {
                float u = (t1 <= t0 + 1e-6 ? (t >= t0 ? 1.0 : 0.0) : clamp((t - t0) / (t1 - t0), 0.0, 1.0));
                col = mix(vFill, vBorder, u) * cov;
            }
        } else if (kind > 9.5 && vUV.w > 0.5) {
            col = vFill * deco_line_cov(screen - vRect.xy, vRect.zw, vParams.x, vUV);
        } else if (kind > 9.5) {
            float soft = max(vParams.z, 0.5);
            float bw = vParams.x;
            float ring = clamp(0.5 - d / (soft * 2.0), 0.0, 1.0) - clamp(0.5 - (d + bw) / (soft * 2.0), 0.0, 1.0);
            float t = clamp((screen.y - vRect.y) / max(vRect.w, 1.0), 0.0, 1.0);
            vec2 arc = ring_arc(screen - vRect.xy, vRect.zw, vRadii, bw);
            col = mix(vFill, vBorder, t) * (ring * dash_cov(arc.x, arc.y, vUV.xyz));
        } else {
            uint flags = uint(max(vParams.z, 0.0) + 0.5);
            bool premultiplied = (flags & 1u) != 0u;
            bool tinted = (flags & 2u) != 0u;
            bool nearest = (flags & 4u) != 0u;
            uint wrap = uint(max(vParams.w, 0.0) + 0.5);
            ivec2 atlasDims = uFoldedAtlas.z > 0 ? uFoldedAtlas.zw : textureSize(uImageAtlas, 0);
            ivec2 atlasMax = max(atlasDims - ivec2(1), ivec2(0));
            vec4 c;
            if (wrap <= 1u) {
                vec2 size = vec2(atlasDims);
                vec2 end = vUV.xy + vUV.zw;
                bool hasBounds = all(greaterThan(vBorder.zw, vBorder.xy));
                vec2 lower = clamp(hasBounds ? vBorder.xy : min(vUV.xy, end), vec2(0.0), size);
                vec2 upper = clamp(hasBounds ? vBorder.zw : max(vUV.xy, end), vec2(0.0), size);
                vec2 lo_f = min(floor(lower + lower * 1.1920929e-7), size - 1.0);
                vec2 hi_f = clamp(ceil(upper - upper * 1.1920929e-7) - 1.0, lo_f, size - 1.0);
                vec2 uv = vUV.xy + (screen - vRect.xy) * vUV.zw / vRect.zw;
                if (nearest) {
                    ivec2 t = clamp(ivec2(floor(uv)), ivec2(lo_f), ivec2(hi_f));
                    c = image_texel(t, premultiplied, flags);
                } else {
                    vec2 pixel = clamp(uv - 0.5, lo_f, hi_f);
                    bool opaque = (flags & 128u) != 0u;
                    bool tapped = false;
                    if (uSRGBBlend != 0 && uImageLinear == 2 && (flags & 56u) == 0u &&
                        uFoldedAtlas.z == 0 && (opaque || !premultiplied)) {
                        c = textureLod(uImageAtlas, (pixel + 0.5) / size, 0.0);
                        tapped = opaque || c.a >= 1.0;
                    }
                    if (!tapped) {
                        ivec2 t0 = ivec2(floor(pixel));
                        ivec2 t1 = min(t0 + ivec2(1), ivec2(hi_f));
                        vec2 f = fract(pixel);
                        c = mix(
                            mix(image_texel(t0, premultiplied, flags), image_texel(ivec2(t1.x, t0.y), premultiplied, flags), f.x),
                            mix(image_texel(ivec2(t0.x, t1.y), premultiplied, flags), image_texel(t1, premultiplied, flags), f.x),
                            f.y
                        );
                    }
                }
            } else if (vBorder.z > 0.0 && vBorder.w > 0.0) {
                ivec2 lo = clamp(ivec2(vUV.xy), ivec2(0), atlasMax);
                ivec2 hi = clamp(max(lo + ivec2(vUV.zw) - ivec2(1), lo), lo, atlasMax);
                ivec2 dim = hi - lo + ivec2(1);
                vec2 uv_pos = (screen - vBorder.xy) * vUV.zw / vBorder.zw;
                if (wrap == 2u) {
                    uv_pos = clamp(uv_pos, vec2(-1.0), vec2(dim) + vec2(1.0));
                } else {
                    vec2 period = vec2(dim) * (wrap == 4u ? 2.0 : 1.0);
                    if (abs(uv_pos.x) > 1048576.0) {
                        uv_pos.x = uv_pos.x - period.x * floor(uv_pos.x / period.x);
                    }
                    if (abs(uv_pos.y) > 1048576.0) {
                        uv_pos.y = uv_pos.y - period.y * floor(uv_pos.y / period.y);
                    }
                }
                if (nearest) {
                    ivec2 b = ivec2(floor(uv_pos));
                    ivec2 t = lo + ivec2(wrap_texel(b.x, dim.x, wrap), wrap_texel(b.y, dim.y, wrap));
                    c = image_texel(t, premultiplied, flags);
                } else {
                    vec2 local = uv_pos - vec2(0.5);
                    vec2 base = floor(local);
                    vec2 f = local - base;
                    ivec2 b = ivec2(base);
                    int tx0 = lo.x + wrap_texel(b.x, dim.x, wrap);
                    int ty0 = lo.y + wrap_texel(b.y, dim.y, wrap);
                    int tx1 = lo.x + wrap_texel(b.x + 1, dim.x, wrap);
                    int ty1 = lo.y + wrap_texel(b.y + 1, dim.y, wrap);
                    c = mix(
                        mix(image_texel(ivec2(tx0, ty0), premultiplied, flags), image_texel(ivec2(tx1, ty0), premultiplied, flags), f.x),
                        mix(image_texel(ivec2(tx0, ty1), premultiplied, flags), image_texel(ivec2(tx1, ty1), premultiplied, flags), f.x),
                        f.y
                    );
                }
            } else {
                c = vec4(0.0);
            }
            float cov = clamp(0.5 - d, 0.0, 1.0);
            if (tinted) {
                col = vFill * (c.a * cov);
            } else {
                if (uSRGBBlend == 0) c.rgb = image_linear_srgb(c.rgb, flags);
                if ((flags & 64u) != 0u) {
                    if (uSRGBBlend != 0) {
                        c.rgb = max(vec3(c.a) - c.rgb, vec3(0.0));
                    } else if (c.a > 0.0) {
                        vec3 x = clamp(c.rgb / c.a, 0.0, 1.0);
                        vec3 inv = 1.0 - mix(1.055 * pow(x, vec3(1.0 / 2.4)) - 0.055, 12.92 * x, lessThanEqual(x, vec3(0.0031308)));
                        c.rgb = mix(pow((inv + 0.055) / 1.055, vec3(2.4)), inv / 12.92, lessThanEqual(inv, vec3(0.04045))) * c.a;
                    }
                }
                col = c * (vFill.a * cov);
            }
        }
    } else if (kind > 4.5 && kind < 5.5) {
        col = vFill * segment_fn(screen, vRadii.xy, vRadii.zw, vParams.x, vParams.z > 0.5);
    } else if (kind > 5.5 && kind < 6.5) {
        col = vFill * triangle_fn(screen, vRadii.xy, vRadii.zw, vUV.xy, uint(vParams.x + 0.5));
    } else if (kind > 2.5) {
        if (kind < 3.5) {
            float spread = vParams.x;
            vec2 ih = max(halfSize - vec2(spread), vec2(0.0));
            vec2 q = screen - center - vUV.xy;
            float lit;
            if (vParams.z < 0.3) {
                lit = box_cov(q, ih, sign(vRadii) * max(abs(vRadii) - vec4(spread), vec4(0.0)));
            } else {
                vec4 radii = max(min(abs(vRadii) - vec4(spread), vec4(min(ih.x, ih.y))), vec4(0.0));
                lit = shadow_fn(q, ih, vParams.z, radii);
            }
            col = vFill * box_cov(screen - center, halfSize, vRadii) * (1.0 - clamp(lit, 0.0, 1.0));
        } else {
            float d = sd_rounded(screen - center, halfSize, vRadii);
            float t = clamp((screen.y - vRect.y) / max(vRect.w, 1.0), 0.0, 1.0);
            float soft = max(vParams.z, 0.5);
            float bw = vParams.x;
            if (bw > 0.0) {
                col = border_over(vFill, mix(vBorder, vUV, t), d, d + bw, soft, bw, vParams.w, any(notEqual(vRadii, vec4(0.0))));
            } else {
                col = mix(vFill, vUV, t) * clamp(0.5 - d / (soft * 2.0), 0.0, 1.0);
            }
        }
    } else {
        bool rotated = vParams.x != 0.0;
        vec2 glyphPoint = rotated ? vPoint : screen;
        if (any(lessThan(glyphPoint, vRect.xy)) || any(greaterThanEqual(glyphPoint, vRect.xy + vRect.zw))) discard;
        ivec2 atlasDims = uFoldedAtlas.x > 0 ? uFoldedAtlas.xy : textureSize(uGlyphAtlas, 0);
        ivec2 maxCoord = max(atlasDims - ivec2(1), ivec2(0));
        float cov;
#if defined(RUNE_OUTLINES) || defined(RUNE_ATLAS_LCD)
#ifdef RUNE_OUTLINES
        if (vRadii.w > 0.0) {
            cov = outline_glyph(vRect, vRadii, vBorder, vParams, vUV, glyphPoint, lcdCoverage);
        } else
#endif
        if (vRadii.x > 0.5 && !(vUV.z > 0.0) && !rotated) {
            int lcdMode = int(floor(vRadii.x + 0.5));
            bool vertical = (lcdMode == 3 || lcdMode == 4);
            bool bgr = (lcdMode == 2 || lcdMode == 4);
            ivec2 offset = ivec2(floor(glyphPoint - vRect.xy));
            ivec2 origin = ivec2(vUV.xy);
            ivec2 logical = max(ivec2(ceil(vRect.zw)), ivec2(1));
            ivec2 tileSpan = vertical ? ivec2(logical.x, logical.y * 3) : ivec2(logical.x * 3, logical.y);
            ivec2 lo = clamp(origin, ivec2(0), maxCoord);
            ivec2 hi = clamp(origin + tileSpan - ivec2(1), lo, maxCoord);
            ivec2 texel = vertical ? (origin + ivec2(offset.x, offset.y * 3)) : (origin + ivec2(offset.x * 3, offset.y));
            ivec2 texStep = vertical ? ivec2(0, 1) : ivec2(1, 0);
            vec3 spatial = vec3(
                glyph_texel(clamp(texel, lo, hi)),
                glyph_texel(clamp(texel + texStep, lo, hi)),
                glyph_texel(clamp(texel + 2 * texStep, lo, hi)));
            vec3 channels = bgr ? spatial.bgr : spatial;
            lcdCoverage = vec4(channels, 1.0);
            cov = (channels.x + channels.y + channels.z) / 3.0;
        } else
#endif
        if (vUV.z > 0.0 || rotated) {
            vec2 p = glyphPoint;
            vec2 span = (vUV.z > 0.0 ? vUV.zw : vRect.zw);
            vec2 local = (p - vRect.xy) * span / max(vRect.zw, vec2(1e-5)) - vec2(0.5);
            ivec2 uv = ivec2(vUV.xy + floor(local));
            vec2 f = fract(local);
            float a00 = glyph_texel(clamp(uv, ivec2(0), maxCoord));
            float a10 = glyph_texel(clamp(uv + ivec2(1, 0), ivec2(0), maxCoord));
            float a01 = glyph_texel(clamp(uv + ivec2(0, 1), ivec2(0), maxCoord));
            float a11 = glyph_texel(clamp(uv + ivec2(1, 1), ivec2(0), maxCoord));
            cov = mix(mix(a00, a10, f.x), mix(a01, a11, f.x), f.y);
        } else {
            ivec2 texel = clamp(ivec2(vUV.xy + floor(screen - vRect.xy)), ivec2(0), maxCoord);
            cov = glyph_texel(texel);
        }
        if (vParams.w < 0.0) {
            col = vec4(roundEven(cov * 255.0) / 255.0);
        } else {
            col = vFill * pow(cov, vParams.w);
        }
    }
    float clipAlpha = clip_alpha_stops(screen, vClip, vFade, uFadeStops);
#ifdef RUNE_INLINE_CUTOUT
    uvec4 layerFade = uvec4(uCutout[1]) | (uvec4(uCutout[2]) << 16u);
    float coverage = cutout_coverage(screen, uCutout[3]) * cutout_coverage(screen, uCutout[4])
        * cutout_coverage(screen, uCutout[5]) * cutout_coverage(screen, uCutout[6]);
    clipAlpha *= clip_alpha_stops(screen, uCutout[0], layerFade, uFadeStops) * coverage;
#endif
    vec4 source = col * clipAlpha;
    bool flatFill = kind == 0.0 && vParams.x == 0.0 && vFill.a > 0.0 && vFill.a < 1.0;
    bool grayMask = kind == 2.0 && vRadii.w == 0.0 && vRadii.x == 0.0
        && vParams.x == 0.0 && vUV.z == 0.0 && vParams.w >= 0.0;
    if (uSRGBBlend != 0 && uInLayer == 0 && (flatFill || grayMask)) {
        // Match the CPU byte blender after the fragment's coverage and clip are known.
        source = roundEven(clamp(source, 0.0, 1.0) * 255.0) / 255.0;
    }
    // The window's UNorm target saturates fragment output before blending.
    // Preserve floating-point range inside isolated layers.
    outColor = uInLayer == 0 ? clamp(source, 0.0, 1.0) : source;
#ifdef RUNE_OUTLINE_LCD
    if (lcdCoverage.w > 0.0) {
        vec3 cov3 = max(lcdCoverage.rgb, vec3(0.0));
        vec3 w = (vParams.w == 1.0)
            ? cov3
            : vec3(
                cov3.r > 0.0 ? pow(cov3.r, vParams.w) : 0.0,
                cov3.g > 0.0 ? pow(cov3.g, vParams.w) : 0.0,
                cov3.b > 0.0 ? pow(cov3.b, vParams.w) : 0.0);
        float meanA = (w.r + w.g + w.b) * (1.0 / 3.0);
        vec4 fillClip = vFill * clipAlpha;
        vec4 lcdColor = vec4(fillClip.rgb * w, fillClip.a * meanA);
        vec4 lcdBlend = vec4(fillClip.a * w, fillClip.a * meanA);
        outColor = uInLayer == 0 ? clamp(lcdColor, 0.0, 1.0) : lcdColor;
        outBlend = uInLayer == 0 ? clamp(lcdBlend, 0.0, 1.0) : lcdBlend;
    } else {
        outBlend = vec4(outColor.a);
    }
#endif
}
#endif // RUNE_BLUR_ATLAS

import Foundation

/// GLSL 330 core and GLSL ES 300 counterpart of the WGSL shader contract.
/// The target stores its first logical row at the top of the texture.
public let elementShaderPreludeGLSL = #"""
struct RuneShaderTex {
    vec4 atlas_uv;
    vec4 place_rect;
    vec2 size;
    uint flags;
    uint _pad;
};

layout(std140) uniform RuneShaderBlock {
    vec2 size;
    vec2 pixel_size;
    vec2 layer_offset;
    vec2 layer_size;
    float scale;
    float time;
    uint param_count;
    uint srgb_blend;
    vec4 params[16];
    RuneShaderTex tex[4];
} u_rune;

struct RuneShaderIn {
    vec4 pos;
    vec2 uv;
};

uniform sampler2D t_src;
uniform sampler2D t_tex0;
uniform sampler2D t_tex1;
uniform sampler2D t_tex2;
uniform sampler2D t_tex3;
layout(location = 0) out vec4 rune_color;

vec2 rune_gl_uv(vec2 uv) {
    return vec2(uv.x, 1.0 - uv.y);
}

ivec2 rune_gl_texel(ivec2 xy, int level) {
    return ivec2(xy.x, textureSize(t_src, level).y - 1 - xy.y);
}

vec2 rune_src_uv(vec2 uv) {
    vec2 tex_px = uv * u_rune.pixel_size - u_rune.layer_offset;
    vec2 max_px = max(u_rune.layer_size - vec2(0.5), vec2(0.5));
    return clamp(tex_px, vec2(0.5), max_px) / vec2(textureSize(t_src, 0));
}

vec4 rune_sample(vec2 uv) {
    vec2 tex_px = uv * u_rune.pixel_size - u_rune.layer_offset;
    if (any(lessThan(tex_px, vec2(0.0))) || any(greaterThan(tex_px, u_rune.layer_size))) {
        return vec4(0.0);
    }
    return textureLod(t_src, rune_gl_uv(rune_src_uv(uv)), 0.0);
}

vec3 rune_linear_to_srgb(vec3 x) {
    vec3 v = clamp(x, vec3(0.0), vec3(1.0));
    return mix(1.055 * pow(v, vec3(1.0 / 2.4)) - 0.055, v * 12.92, lessThanEqual(v, vec3(0.0031308)));
}

vec3 rune_srgb_to_linear(vec3 x) {
    vec3 v = clamp(x, vec3(0.0), vec3(1.0));
    return mix(pow((v + 0.055) / 1.055, vec3(2.4)), v / 12.92, lessThanEqual(v, vec3(0.04045)));
}

vec4 rune_to_srgb(vec4 c) {
    if (c.a <= 0.0) return vec4(0.0);
    vec3 straight = c.rgb / c.a;
    return vec4(u_rune.srgb_blend != 0u ? straight : rune_linear_to_srgb(straight), c.a);
}

vec4 rune_from_srgb(vec4 c) {
    float a = clamp(c.a, 0.0, 1.0);
    vec3 straight = u_rune.srgb_blend != 0u ? clamp(c.rgb, vec3(0.0), vec3(1.0)) : rune_srgb_to_linear(c.rgb);
    return vec4(straight * a, a);
}

vec4 rune_sample_srgb(vec2 uv) { return rune_to_srgb(rune_sample(uv)); }

vec3 rune_p3_to_srgb_linear(vec3 c) {
    return vec3(1.2249402 * c.r - 0.22494018 * c.g,
               -0.042056955 * c.r + 1.042057 * c.g,
               -0.019637555 * c.r - 0.07863605 * c.g + 1.0982736 * c.b);
}

// WebGL always uses raw RGBA8 and keeps the wire flags intact. Native
// GL can bind either raw or sRGB, so it marks mismatches at bind time.
bool rune_tex_needs_transfer(uint flags) {
#ifdef RUNE_WEBGL
    return (flags & 16u) == 0u;
#else
    return (flags & 256u) != 0u;
#endif
}

vec4 rune_tex_source(vec4 input_color, uint flags) {
    vec3 c = input_color.rgb;
    if (rune_tex_needs_transfer(flags)) {
        c = (flags & 16u) != 0u ? rune_linear_to_srgb(c) : rune_srgb_to_linear(c);
    }
    if ((flags & 32u) != 0u) {
        c = vec3(1.660491 * c.r - 0.5876411 * c.g - 0.07284986 * c.b,
                 -0.12455048 * c.r + 1.1328999 * c.g - 0.008349422 * c.b,
                 -0.018150764 * c.r - 0.1005789 * c.g + 1.1187297 * c.b);
    }
    return vec4(c, input_color.a);
}

vec4 rune_tex_convert(vec4 c, bool premultiplied, bool display_p3) {
    if (u_rune.srgb_blend != 0u) {
        if (c.a <= 0.0) return vec4(0.0);
        vec3 lin = premultiplied && c.a < 1.0 ? c.rgb / c.a : c.rgb;
        if (display_p3) lin = rune_p3_to_srgb_linear(lin);
        return vec4(rune_linear_to_srgb(lin) * c.a, c.a);
    }
    return premultiplied ? c : vec4(c.rgb * c.a, c.a);
}

vec4 rune_tex_at(sampler2D input_tex, RuneShaderTex slot, ivec2 pos) {
    if (slot._pad == 0u) return texelFetch(input_tex, pos, 0);
    int index = pos.y * int(slot._pad) + pos.x;
    int stride = textureSize(input_tex, 0).x;
    return texelFetch(input_tex, ivec2(index % stride, index / stride), 0);
}

vec4 rune_tex_sample(sampler2D input_tex, RuneShaderTex slot, vec2 uv) {
    if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) return vec4(0.0);
    if (slot.atlas_uv.z <= 0.0 || slot.atlas_uv.w <= 0.0 ||
        slot.place_rect.z <= 0.0 || slot.place_rect.w <= 0.0) return vec4(0.0);
    vec2 p = uv * u_rune.pixel_size - slot.place_rect.xy;
    if (p.x < 0.0 || p.y < 0.0 || p.x > slot.place_rect.z || p.y > slot.place_rect.w) return vec4(0.0);
    bool premul = (slot.flags & 1u) != 0u;
    bool p3 = (slot.flags & 8u) != 0u;
    ivec2 lo = ivec2(slot.atlas_uv.xy);
    ivec2 hi = max(lo + ivec2(slot.atlas_uv.zw) - ivec2(1), lo);
    vec2 coord = p * slot.atlas_uv.zw / slot.place_rect.zw;
    vec4 c;
    if ((slot.flags & 4u) != 0u) {
        ivec2 pos = clamp(lo + ivec2(floor(coord)), lo, hi);
        c = rune_tex_convert(rune_tex_source(rune_tex_at(input_tex, slot, pos), slot.flags), premul, p3);
    } else if (premul && u_rune.srgb_blend == 0u && slot._pad == 0u &&
               !rune_tex_needs_transfer(slot.flags) && (slot.flags & 32u) == 0u) {
        vec2 at = clamp(vec2(lo) + coord, vec2(lo) + vec2(0.5), vec2(hi) + vec2(0.5));
        c = textureLod(input_tex, at / vec2(textureSize(input_tex, 0)), 0.0);
    } else {
        vec2 base = floor(coord - vec2(0.5));
        vec2 f = coord - vec2(0.5) - base;
        ivec2 t0 = clamp(lo + ivec2(base), lo, hi);
        ivec2 t1 = clamp(lo + ivec2(base) + ivec2(1), lo, hi);
        ivec2 t10 = ivec2(t1.x, t0.y);
        ivec2 t01 = ivec2(t0.x, t1.y);
        vec4 c00 = rune_tex_convert(rune_tex_source(rune_tex_at(input_tex, slot, t0), slot.flags), premul, p3);
        vec4 c10 = rune_tex_convert(rune_tex_source(rune_tex_at(input_tex, slot, t10), slot.flags), premul, p3);
        vec4 c01 = rune_tex_convert(rune_tex_source(rune_tex_at(input_tex, slot, t01), slot.flags), premul, p3);
        vec4 c11 = rune_tex_convert(rune_tex_source(rune_tex_at(input_tex, slot, t1), slot.flags), premul, p3);
        c = mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
    }
    if (p3 && u_rune.srgb_blend == 0u) c.rgb = rune_p3_to_srgb_linear(c.rgb);
    return c;
}

vec4 rune_tex0(vec2 uv) { return rune_tex_sample(t_tex0, u_rune.tex[0], uv); }
vec4 rune_tex0_srgb(vec2 uv) { return rune_to_srgb(rune_tex0(uv)); }
vec2 rune_tex0_size() { return u_rune.tex[0].size; }

vec4 rune_tex1(vec2 uv) { return rune_tex_sample(t_tex1, u_rune.tex[1], uv); }
vec4 rune_tex1_srgb(vec2 uv) { return rune_to_srgb(rune_tex1(uv)); }
vec2 rune_tex1_size() { return u_rune.tex[1].size; }

vec4 rune_tex2(vec2 uv) { return rune_tex_sample(t_tex2, u_rune.tex[2], uv); }
vec4 rune_tex2_srgb(vec2 uv) { return rune_to_srgb(rune_tex2(uv)); }
vec2 rune_tex2_size() { return u_rune.tex[2].size; }

vec4 rune_tex3(vec2 uv) { return rune_tex_sample(t_tex3, u_rune.tex[3], uv); }
vec4 rune_tex3_srgb(vec2 uv) { return rune_to_srgb(rune_tex3(uv)); }
vec2 rune_tex3_size() { return u_rune.tex[3].size; }

vec2 rune_tex_size(uint index) { return u_rune.tex[min(index, 3u)].size; }

float rune_param(uint index) {
    uint bounded = min(index, 63u);
    return u_rune.params[bounded >> 2u][bounded & 3u];
}
"""#

/// Emits a complete fragment body for the same WGSL element API as Metal.
/// The platform sets the version and, for GLES, default precision.
public enum ElementShaderGLSL {
    public static func source(for spec: ShaderSpec) throws -> String {
        guard spec.language == .wgsl else {
            throw ElementShaderSourceError("Native MSL requires Metal")
        }
        var parser = try WGSLToGLSL(spec.source)
        let body = try parser.translate(entryPoint: spec.entryPoint)
        return elementShaderPreludeGLSL + "\n" + body
    }
}

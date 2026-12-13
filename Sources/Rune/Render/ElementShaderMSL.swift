import Foundation

// MARK: - Element shader preludes and MSL assembly (`render/element_shader.rs`)

/// WGSL prelude Rune prepends before every caller WGSL element fragment shader
/// (`ELEMENT_SHADER_PRELUDE_WGSL`). On WebGPU the reserved descriptor word carries
/// the logical row width when a wide atlas is folded to fit the device's texture limits.
public let elementShaderPreludeWGSL: String = #"""

struct RuneShaderTex {
    atlas_uv: vec4<f32>,
    place_rect: vec4<f32>,
    size: vec2<f32>,
    flags: u32,
    _pad: u32,
};

struct RuneShaderUniforms {
    size: vec2<f32>,
    pixel_size: vec2<f32>,
    layer_offset: vec2<f32>,
    layer_size: vec2<f32>,
    scale: f32,
    time: f32,
    param_count: u32,
    srgb_blend: u32,
    params: array<vec4<f32>, 16>,
    tex: array<RuneShaderTex, 4>,
};

struct RuneShaderIn {
    @builtin(position) pos: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

@group(0) @binding(0) var t_src: texture_2d<f32>;
@group(0) @binding(1) var s_src: sampler;
@group(0) @binding(2) var<uniform> u_rune: RuneShaderUniforms;
@group(0) @binding(3) var t_tex0: texture_2d<f32>;
@group(0) @binding(4) var t_tex1: texture_2d<f32>;
@group(0) @binding(5) var t_tex2: texture_2d<f32>;
@group(0) @binding(6) var t_tex3: texture_2d<f32>;

@vertex
fn rune_vs_main(@builtin(vertex_index) vi: u32) -> RuneShaderIn {
    let x = f32((vi << 1u) & 2u);
    let y = f32(vi & 2u);
    let layer_uv = vec2<f32>(x, 1.0 - y);
    let el_px = layer_uv * u_rune.layer_size + u_rune.layer_offset;
    let safe_size = max(u_rune.pixel_size, vec2<f32>(1.0));
    var out: RuneShaderIn;
    out.pos = vec4<f32>(x * 2.0 - 1.0, y * 2.0 - 1.0, 0.0, 1.0);
    out.uv = el_px / safe_size;
    return out;
}

fn rune_src_uv(uv: vec2<f32>) -> vec2<f32> {
    let tex_px = uv * u_rune.pixel_size - u_rune.layer_offset;
    let max_px = max(u_rune.layer_size - vec2<f32>(0.5), vec2<f32>(0.5));
    let clamped = clamp(tex_px, vec2<f32>(0.5), max_px);
    return clamped / vec2<f32>(textureDimensions(t_src));
}

fn rune_sample(uv: vec2<f32>) -> vec4<f32> {
    let tex_px = uv * u_rune.pixel_size - u_rune.layer_offset;
    if (tex_px.x < 0.0 || tex_px.y < 0.0 || tex_px.x > u_rune.layer_size.x || tex_px.y > u_rune.layer_size.y) {
        return vec4<f32>(0.0);
    }
    return textureSampleLevel(t_src, s_src, rune_src_uv(uv), 0.0);
}

fn rune_linear_to_srgb(x: vec3<f32>) -> vec3<f32> {
    let v = clamp(x, vec3<f32>(0.0), vec3<f32>(1.0));
    return select(1.055 * pow(v, vec3<f32>(1.0 / 2.4)) - 0.055, v * 12.92, v <= vec3<f32>(0.0031308));
}

fn rune_srgb_to_linear(x: vec3<f32>) -> vec3<f32> {
    let v = clamp(x, vec3<f32>(0.0), vec3<f32>(1.0));
    return select(pow((v + 0.055) / 1.055, vec3<f32>(2.4)), v / 12.92, v <= vec3<f32>(0.04045));
}

fn rune_to_srgb(c: vec4<f32>) -> vec4<f32> {
    if (c.a <= 0.0) {
        return vec4<f32>(0.0);
    }
    let straight = c.rgb / c.a;
    if (u_rune.srgb_blend != 0u) {
        return vec4<f32>(straight, c.a);
    }
    return vec4<f32>(rune_linear_to_srgb(straight), c.a);
}

fn rune_from_srgb(c: vec4<f32>) -> vec4<f32> {
    let a = clamp(c.a, 0.0, 1.0);
    if (u_rune.srgb_blend != 0u) {
        return vec4<f32>(clamp(c.rgb, vec3<f32>(0.0), vec3<f32>(1.0)) * a, a);
    }
    return vec4<f32>(rune_srgb_to_linear(c.rgb) * a, a);
}

fn rune_sample_srgb(uv: vec2<f32>) -> vec4<f32> {
    return rune_to_srgb(rune_sample(uv));
}

fn rune_p3_to_srgb_linear(c: vec3<f32>) -> vec3<f32> {
    return vec3<f32>(
        1.2249402 * c.r - 0.22494018 * c.g,
        -0.042056955 * c.r + 1.042057 * c.g,
        -0.019637555 * c.r - 0.07863605 * c.g + 1.0982736 * c.b,
    );
}

// WebGPU always binds the atlas as rgba8unorm-srgb. Undo the implicit
// decode on linear input before filtering, keeping the public slot flags intact.
fn rune_tex_source(input_color: vec4<f32>, flags: u32) -> vec4<f32> {
    var c = input_color.rgb;
    if ((flags & 16u) != 0u) { c = rune_linear_to_srgb(c); }
    if ((flags & 32u) != 0u) {
        c = vec3<f32>(1.660491 * c.r - 0.5876411 * c.g - 0.07284986 * c.b,
                      -0.12455048 * c.r + 1.1328999 * c.g - 0.008349422 * c.b,
                      -0.018150764 * c.r - 0.1005789 * c.g + 1.1187297 * c.b);
    }
    return vec4<f32>(c, input_color.a);
}

fn rune_tex_convert(c: vec4<f32>, premultiplied: bool, display_p3: bool) -> vec4<f32> {
    if (u_rune.srgb_blend != 0u) {
        if (c.a <= 0.0) {
            return vec4<f32>(0.0);
        }
        let lin = select(c.rgb, c.rgb / c.a, premultiplied && c.a < 1.0);
        let srgb_lin = select(lin, rune_p3_to_srgb_linear(lin), display_p3);
        return vec4<f32>(rune_linear_to_srgb(srgb_lin) * c.a, c.a);
    }
    if (premultiplied) {
        return c;
    }
    return vec4<f32>(c.rgb * c.a, c.a);
}

fn rune_tex_at(tex: texture_2d<f32>, slot: RuneShaderTex, pos: vec2<i32>) -> vec4<f32> {
    if (slot._pad == 0u) { return textureLoad(tex, pos, 0); }
    let index = pos.y * i32(slot._pad) + pos.x;
    let stride = i32(textureDimensions(tex, 0).x);
    return textureLoad(tex, vec2<i32>(index % stride, index / stride), 0);
}

fn rune_tex_sample(tex: texture_2d<f32>, slot: RuneShaderTex, uv: vec2<f32>) -> vec4<f32> {
    if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) { return vec4<f32>(0.0); }
    if (slot.atlas_uv.z <= 0.0 || slot.atlas_uv.w <= 0.0 || slot.place_rect.z <= 0.0 || slot.place_rect.w <= 0.0) {
        return vec4<f32>(0.0);
    }
    let local_px = uv * u_rune.pixel_size - slot.place_rect.xy;
    if (local_px.x < 0.0 || local_px.y < 0.0 || local_px.x > slot.place_rect.z || local_px.y > slot.place_rect.w) {
        return vec4<f32>(0.0);
    }
    let premultiplied = (slot.flags & 1u) != 0u;
    let nearest = (slot.flags & 4u) != 0u;
    let display_p3 = (slot.flags & 8u) != 0u;
    let srgb_blend = u_rune.srgb_blend != 0u;
    let lo = vec2<i32>(slot.atlas_uv.xy);
    let hi = max(lo + vec2<i32>(slot.atlas_uv.zw) - vec2<i32>(1), lo);
    let uv_pos = local_px * slot.atlas_uv.zw / slot.place_rect.zw;
    var c: vec4<f32>;
    if (nearest) {
        let t = clamp(lo + vec2<i32>(floor(uv_pos)), lo, hi);
        c = rune_tex_convert(rune_tex_source(rune_tex_at(tex, slot, t), slot.flags), premultiplied, display_p3);
    } else if (premultiplied && !srgb_blend && slot._pad == 0u && (slot.flags & (16u | 32u)) == 0u) {
        let tex_dim = vec2<f32>(textureDimensions(tex, 0));
        let lo_f = vec2<f32>(lo);
        let hi_f = vec2<f32>(hi);
        let sample_uv = clamp(lo_f + uv_pos, lo_f + vec2<f32>(0.5), hi_f + vec2<f32>(0.5)) / tex_dim;
        c = textureSampleLevel(tex, s_src, sample_uv, 0.0);
    } else {
        let local = uv_pos - vec2<f32>(0.5);
        let base = floor(local);
        let f = local - base;
        let t0 = clamp(lo + vec2<i32>(base), lo, hi);
        let t1 = clamp(lo + vec2<i32>(base) + vec2<i32>(1, 1), lo, hi);
        let c00 = rune_tex_convert(rune_tex_source(rune_tex_at(tex, slot, t0), slot.flags), premultiplied, display_p3);
        let c10 = rune_tex_convert(rune_tex_source(rune_tex_at(tex, slot, vec2<i32>(t1.x, t0.y)), slot.flags), premultiplied, display_p3);
        let c01 = rune_tex_convert(rune_tex_source(rune_tex_at(tex, slot, vec2<i32>(t0.x, t1.y)), slot.flags), premultiplied, display_p3);
        let c11 = rune_tex_convert(rune_tex_source(rune_tex_at(tex, slot, t1), slot.flags), premultiplied, display_p3);
        c = mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
    }
    if (display_p3 && !srgb_blend) {
        c = vec4<f32>(rune_p3_to_srgb_linear(c.rgb), c.a);
    }
    return c;
}

fn rune_tex0(uv: vec2<f32>) -> vec4<f32> { return rune_tex_sample(t_tex0, u_rune.tex[0], uv); }
fn rune_tex1(uv: vec2<f32>) -> vec4<f32> { return rune_tex_sample(t_tex1, u_rune.tex[1], uv); }
fn rune_tex2(uv: vec2<f32>) -> vec4<f32> { return rune_tex_sample(t_tex2, u_rune.tex[2], uv); }
fn rune_tex3(uv: vec2<f32>) -> vec4<f32> { return rune_tex_sample(t_tex3, u_rune.tex[3], uv); }

fn rune_tex0_srgb(uv: vec2<f32>) -> vec4<f32> { return rune_to_srgb(rune_tex0(uv)); }
fn rune_tex1_srgb(uv: vec2<f32>) -> vec4<f32> { return rune_to_srgb(rune_tex1(uv)); }
fn rune_tex2_srgb(uv: vec2<f32>) -> vec4<f32> { return rune_to_srgb(rune_tex2(uv)); }
fn rune_tex3_srgb(uv: vec2<f32>) -> vec4<f32> { return rune_to_srgb(rune_tex3(uv)); }

fn rune_tex0_size() -> vec2<f32> { return u_rune.tex[0].size; }
fn rune_tex1_size() -> vec2<f32> { return u_rune.tex[1].size; }
fn rune_tex2_size() -> vec2<f32> { return u_rune.tex[2].size; }
fn rune_tex3_size() -> vec2<f32> { return u_rune.tex[3].size; }

fn rune_tex_size(index: u32) -> vec2<f32> {
    return u_rune.tex[min(index, 3u)].size;
}

fn rune_param(index: u32) -> f32 {
    let clamped = min(index, 63u);
    let v = u_rune.params[clamped >> 2u];
    let lane = clamped & 3u;
    if (lane == 0u) { return v.x; }
    if (lane == 1u) { return v.y; }
    if (lane == 2u) { return v.z; }
    return v.w;
}

"""#

/// Metal Shading Language counterpart of `elementShaderPreludeWGSL`.
///
/// MSL has no program-scope resource bindings, so the texture, sampler and uniform block travel
/// in a `RuneEnv` that every helper (and every translated WGSL function) takes first:
/// `rune_sample(rune_env, uv)`, `rune_param(rune_env, 0u)`, `rune_env.u->time`. A native MSL
/// element shader is a plain function `float4 fs_main(thread const RuneEnv& rune_env, RuneShaderIn in)`;
/// Rune appends the `fragment` entry that builds the environment and calls it.
public let elementShaderPreludeMSL: String = #"""
#include <metal_stdlib>
using namespace metal;

struct RuneShaderTex {
    float4 atlas_uv;
    float4 place_rect;
    float2 size;
    uint flags;
    uint _pad;
};

struct RuneShaderUniforms {
    float2 size;
    float2 pixel_size;
    float2 layer_offset;
    float2 layer_size;
    float scale;
    float time;
    uint param_count;
    uint srgb_blend;
    float4 params[16];
    RuneShaderTex tex[4];
};

struct RuneShaderIn {
    float4 pos [[position]];
    float2 uv;
};

struct RuneEnv {
    texture2d<float> t_src;
    sampler s_src;
    constant RuneShaderUniforms* u;
    texture2d<float> t_tex0;
    texture2d<float> t_tex1;
    texture2d<float> t_tex2;
    texture2d<float> t_tex3;
};

vertex RuneShaderIn rune_vs_main(uint vi [[vertex_id]], constant RuneShaderUniforms& u_rune [[buffer(0)]]) {
    float x = float((vi << 1u) & 2u);
    float y = float(vi & 2u);
    float2 layer_uv = float2(x, 1.0 - y);
    float2 el_px = layer_uv * u_rune.layer_size + u_rune.layer_offset;
    float2 safe_size = max(u_rune.pixel_size, float2(1.0));
    RuneShaderIn out;
    out.pos = float4(x * 2.0 - 1.0, y * 2.0 - 1.0, 0.0, 1.0);
    out.uv = el_px / safe_size;
    return out;
}

static inline float2 rune_src_uv(thread const RuneEnv& rune_env, float2 uv) {
    constant RuneShaderUniforms& u = *rune_env.u;
    float2 tex_px = uv * u.pixel_size - u.layer_offset;
    float2 max_px = max(u.layer_size - float2(0.5), float2(0.5));
    float2 clamped = clamp(tex_px, float2(0.5), max_px);
    return clamped / float2(float(rune_env.t_src.get_width()), float(rune_env.t_src.get_height()));
}

static inline float4 rune_sample(thread const RuneEnv& rune_env, float2 uv) {
    constant RuneShaderUniforms& u = *rune_env.u;
    float2 tex_px = uv * u.pixel_size - u.layer_offset;
    if (tex_px.x < 0.0 || tex_px.y < 0.0 || tex_px.x > u.layer_size.x || tex_px.y > u.layer_size.y) {
        return float4(0.0);
    }
    return rune_env.t_src.sample(rune_env.s_src, rune_src_uv(rune_env, uv), level(0.0));
}

static inline float3 rune_linear_to_srgb(thread const RuneEnv& rune_env, float3 x) {
    float3 v = clamp(x, float3(0.0), float3(1.0));
    return select(1.055 * pow(v, float3(1.0 / 2.4)) - 0.055, v * 12.92, v <= float3(0.0031308));
}

static inline float3 rune_srgb_to_linear(thread const RuneEnv& rune_env, float3 x) {
    float3 v = clamp(x, float3(0.0), float3(1.0));
    return select(pow((v + 0.055) / 1.055, float3(2.4)), v / 12.92, v <= float3(0.04045));
}

static inline float4 rune_to_srgb(thread const RuneEnv& rune_env, float4 c) {
    if (c.a <= 0.0) {
        return float4(0.0);
    }
    float3 straight = c.rgb / c.a;
    if (rune_env.u->srgb_blend != 0u) {
        return float4(straight, c.a);
    }
    return float4(rune_linear_to_srgb(rune_env, straight), c.a);
}

static inline float4 rune_from_srgb(thread const RuneEnv& rune_env, float4 c) {
    float a = clamp(c.a, 0.0, 1.0);
    if (rune_env.u->srgb_blend != 0u) {
        return float4(clamp(c.rgb, float3(0.0), float3(1.0)) * a, a);
    }
    return float4(rune_srgb_to_linear(rune_env, c.rgb) * a, a);
}

static inline float4 rune_sample_srgb(thread const RuneEnv& rune_env, float2 uv) {
    return rune_to_srgb(rune_env, rune_sample(rune_env, uv));
}

static inline float3 rune_p3_to_srgb_linear(thread const RuneEnv& rune_env, float3 c) {
    return float3(1.2249402 * c.r - 0.22494018 * c.g,
               -0.042056955 * c.r + 1.042057 * c.g,
               -0.019637555 * c.r - 0.07863605 * c.g + 1.0982736 * c.b);
}

// Correct the transfer of the bound view before filtering. Bit 256
// is set at binding time and does not change the image's stored flags.
static inline float4 rune_tex_source(thread const RuneEnv& rune_env, float4 input_color, uint flags) {
    float3 c = input_color.rgb;
    if ((flags & 256u) != 0u) {
        c = (flags & 16u) != 0u ? rune_linear_to_srgb(rune_env, c) : rune_srgb_to_linear(rune_env, c);
    }
    if ((flags & 32u) != 0u) {
        c = float3(1.660491 * c.r - 0.5876411 * c.g - 0.07284986 * c.b,
                 -0.12455048 * c.r + 1.1328999 * c.g - 0.008349422 * c.b,
                 -0.018150764 * c.r - 0.1005789 * c.g + 1.1187297 * c.b);
    }
    return float4(c, input_color.a);
}

static inline float4 rune_tex_convert(thread const RuneEnv& rune_env, float4 c, bool premultiplied, bool display_p3) {
    if (rune_env.u->srgb_blend != 0u) {
        if (c.a <= 0.0) return float4(0.0);
        float3 lin = premultiplied && c.a < 1.0 ? c.rgb / c.a : c.rgb;
        if (display_p3) lin = rune_p3_to_srgb_linear(rune_env, lin);
        return float4(rune_linear_to_srgb(rune_env, lin) * c.a, c.a);
    }
    return premultiplied ? c : float4(c.rgb * c.a, c.a);
}

static inline float4 rune_tex_sample(thread const RuneEnv& rune_env, texture2d<float> input_tex, RuneShaderTex slot, float2 uv) {
    if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) return float4(0.0);
    if (slot.atlas_uv.z <= 0.0 || slot.atlas_uv.w <= 0.0 ||
        slot.place_rect.z <= 0.0 || slot.place_rect.w <= 0.0) return float4(0.0);
    float2 p = uv * rune_env.u->pixel_size - slot.place_rect.xy;
    if (p.x < 0.0 || p.y < 0.0 || p.x > slot.place_rect.z || p.y > slot.place_rect.w) return float4(0.0);
    bool premul = (slot.flags & 1u) != 0u;
    bool p3 = (slot.flags & 8u) != 0u;
    int2 lo = int2(slot.atlas_uv.xy);
    int2 hi = max(lo + int2(slot.atlas_uv.zw) - int2(1), lo);
    float2 coord = p * slot.atlas_uv.zw / slot.place_rect.zw;
    float4 c;
    if ((slot.flags & 4u) != 0u) {
        int2 pos = clamp(lo + int2(floor(coord)), lo, hi);
        c = rune_tex_convert(rune_env, rune_tex_source(rune_env, input_tex.read(uint2(pos), 0), slot.flags), premul, p3);
    } else if (premul && rune_env.u->srgb_blend == 0u && (slot.flags & 288u) == 0u) {
        float2 at = clamp(float2(lo) + coord, float2(lo) + float2(0.5), float2(hi) + float2(0.5));
        c = input_tex.sample(rune_env.s_src, at / float2(float(input_tex.get_width()), float(input_tex.get_height())), level(0.0));
    } else {
        float2 base = floor(coord - float2(0.5));
        float2 f = coord - float2(0.5) - base;
        int2 t0 = clamp(lo + int2(base), lo, hi);
        int2 t1 = clamp(lo + int2(base) + int2(1), lo, hi);
        int2 t10 = int2(t1.x, t0.y);
        int2 t01 = int2(t0.x, t1.y);
        float4 c00 = rune_tex_convert(rune_env, rune_tex_source(rune_env, input_tex.read(uint2(t0), 0), slot.flags), premul, p3);
        float4 c10 = rune_tex_convert(rune_env, rune_tex_source(rune_env, input_tex.read(uint2(t10), 0), slot.flags), premul, p3);
        float4 c01 = rune_tex_convert(rune_env, rune_tex_source(rune_env, input_tex.read(uint2(t01), 0), slot.flags), premul, p3);
        float4 c11 = rune_tex_convert(rune_env, rune_tex_source(rune_env, input_tex.read(uint2(t1), 0), slot.flags), premul, p3);
        c = mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
    }
    if (p3 && rune_env.u->srgb_blend == 0u) c.rgb = rune_p3_to_srgb_linear(rune_env, c.rgb);
    return c;
}

static inline float4 rune_tex0(thread const RuneEnv& rune_env, float2 uv) { return rune_tex_sample(rune_env, rune_env.t_tex0, rune_env.u->tex[0], uv); }
static inline float4 rune_tex0_srgb(thread const RuneEnv& rune_env, float2 uv) { return rune_to_srgb(rune_env, rune_tex0(rune_env, uv)); }
static inline float2 rune_tex0_size(thread const RuneEnv& rune_env) { return rune_env.u->tex[0].size; }

static inline float4 rune_tex1(thread const RuneEnv& rune_env, float2 uv) { return rune_tex_sample(rune_env, rune_env.t_tex1, rune_env.u->tex[1], uv); }
static inline float4 rune_tex1_srgb(thread const RuneEnv& rune_env, float2 uv) { return rune_to_srgb(rune_env, rune_tex1(rune_env, uv)); }
static inline float2 rune_tex1_size(thread const RuneEnv& rune_env) { return rune_env.u->tex[1].size; }

static inline float4 rune_tex2(thread const RuneEnv& rune_env, float2 uv) { return rune_tex_sample(rune_env, rune_env.t_tex2, rune_env.u->tex[2], uv); }
static inline float4 rune_tex2_srgb(thread const RuneEnv& rune_env, float2 uv) { return rune_to_srgb(rune_env, rune_tex2(rune_env, uv)); }
static inline float2 rune_tex2_size(thread const RuneEnv& rune_env) { return rune_env.u->tex[2].size; }

static inline float4 rune_tex3(thread const RuneEnv& rune_env, float2 uv) { return rune_tex_sample(rune_env, rune_env.t_tex3, rune_env.u->tex[3], uv); }
static inline float4 rune_tex3_srgb(thread const RuneEnv& rune_env, float2 uv) { return rune_to_srgb(rune_env, rune_tex3(rune_env, uv)); }
static inline float2 rune_tex3_size(thread const RuneEnv& rune_env) { return rune_env.u->tex[3].size; }

static inline float2 rune_tex_size(thread const RuneEnv& rune_env, uint index) { return rune_env.u->tex[min(index, 3u)].size; }

static inline float rune_param(thread const RuneEnv& rune_env, uint index) {
    uint clamped = min(index, 63u);
    float4 v = rune_env.u->params[clamped >> 2u];
    return v[clamped & 3u];
}

"""#

/// Fragment function name of the assembled Metal entry point.
public let elementShaderMSLFragmentName = "rune_element_fs"
/// Vertex function name of the assembled Metal entry point.
public let elementShaderMSLVertexName = "rune_vs_main"

/// Why an element shader could not be assembled into MSL.
public struct ElementShaderSourceError: Error, Sendable, Equatable, CustomStringConvertible {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

public enum ElementShaderMSL {
    /// Full MSL source for `spec`: the prelude, the caller code (translated from WGSL when needed)
    /// and a `fragment` wrapper named `elementShaderMSLFragmentName` that calls the entry point.
    public static func source(for spec: ShaderSpec) throws -> String {
        try source(for: spec, features: nil)
    }

    static func source(for spec: ShaderSpec, features: GpuRequiredFeatures?) throws -> String {
        let body: String
        let entryArgs: String
        switch spec.language {
        case .msl:
            body = spec.source
            entryArgs = "rune_env, in"
        case .wgsl:
            let translated = try WGSLToMSL.translate(spec.source, entryPoint: spec.entryPoint, features: features)
            body = translated.source
            entryArgs = (["rune_env"] + translated.entryArguments).joined(separator: ", ")
        }
        guard isIdentifier(spec.entryPoint) else {
            throw ElementShaderSourceError("entry point '\(spec.entryPoint)' is not an identifier")
        }
        let entry = spec.language == .wgsl ? WGSLToMSL.mangle(spec.entryPoint) : spec.entryPoint
        return elementShaderPreludeMSL + body + """


        fragment float4 \(elementShaderMSLFragmentName)(
            RuneShaderIn in [[stage_in]],
            texture2d<float> t_src [[texture(0)]],
            texture2d<float> t_tex0 [[texture(1)]],
            texture2d<float> t_tex1 [[texture(2)]],
            texture2d<float> t_tex2 [[texture(3)]],
            texture2d<float> t_tex3 [[texture(4)]],
            sampler s_src [[sampler(0)]],
            constant RuneShaderUniforms& u_rune [[buffer(0)]]
        ) {
            RuneEnv rune_env{t_src, s_src, &u_rune, t_tex0, t_tex1, t_tex2, t_tex3};
            return float4(\(entry)(\(entryArgs)));
        }

        """
    }

    static func isIdentifier(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, first == "_" || CharacterSet.letters.contains(first) else { return false }
        return s.unicodeScalars.allSatisfy { $0 == "_" || CharacterSet.alphanumerics.contains($0) }
    }
}

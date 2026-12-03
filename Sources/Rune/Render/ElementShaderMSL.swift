import Foundation

// MARK: - Element shader preludes and MSL assembly (`render/element_shader.rs`)

/// WGSL prelude Rune prepends before every caller WGSL element fragment shader
/// (`ELEMENT_SHADER_PRELUDE_WGSL`). Kept byte-identical to upstream for browser WebGPU hosts and
/// for documentation; on Metal the same contract is provided by `elementShaderPreludeMSL`.
public let elementShaderPreludeWGSL: String = #"""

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
};

struct RuneShaderIn {
    @builtin(position) pos: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

@group(0) @binding(0) var t_src: texture_2d<f32>;
@group(0) @binding(1) var s_src: sampler;
@group(0) @binding(2) var<uniform> u_rune: RuneShaderUniforms;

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
};

struct RuneShaderIn {
    float4 pos [[position]];
    float2 uv;
};

struct RuneEnv {
    texture2d<float> t_src;
    sampler s_src;
    constant RuneShaderUniforms* u;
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
        let body: String
        let entryArgs: String
        switch spec.language {
        case .msl:
            body = spec.source
            entryArgs = "rune_env, in"
        case .wgsl:
            let translated = try WGSLToMSL.translate(spec.source, entryPoint: spec.entryPoint)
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
            sampler s_src [[sampler(0)]],
            constant RuneShaderUniforms& u_rune [[buffer(0)]]
        ) {
            RuneEnv rune_env{t_src, s_src, &u_rune};
            return float4(\(entry)(\(entryArgs)));
        }

        """
    }

    static func isIdentifier(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, first == "_" || CharacterSet.letters.contains(first) else { return false }
        return s.unicodeScalars.allSatisfy { $0 == "_" || CharacterSet.alphanumerics.contains($0) }
    }
}

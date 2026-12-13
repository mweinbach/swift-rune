// R8 separable alpha passes, rune-render/layers/drop_shadow/wgsl.rs.

struct DropShadowBlurUniforms {
    config: vec4<f32>,
    mapping: vec4<f32>,
    src_info: vec4<f32>,
    taps: array<vec4<f32>, 128>,
};

@group(0) @binding(0) var source: texture_2d<f32>;
@group(0) @binding(1) var linear: sampler;
@group(0) @binding(2) var<uniform> u: DropShadowBlurUniforms;

@vertex
fn vs(@builtin(vertex_index) v: u32) -> @builtin(position) vec4<f32> {
    return vec4<f32>(f32((v << 1u) & 2u) * 2.0 - 1.0, f32(v & 2u) * 2.0 - 1.0, 0.0, 1.0);
}

fn bounded_load_a(p: vec2<i32>, src_size: vec2<f32>, additive: bool) -> f32 {
    if (any(p < vec2<i32>(0)) || any(p >= vec2<i32>(src_size))) {
        return 0.0;
    }
    let a = textureLoad(source, p, 0).a;
    return select(a, clamp(a, 0.0, 1.0), additive);
}

fn sample_zero_rgba_a(q: vec2<f32>, src_size: vec2<f32>, additive: bool) -> f32 {
    if (additive) {
        let local = q - vec2<f32>(0.5);
        let base = vec2<i32>(floor(local));
        let f = fract(local);
        let a = bounded_load_a(base, src_size, true);
        let b = bounded_load_a(base + vec2<i32>(1, 0), src_size, true);
        let c = bounded_load_a(base + vec2<i32>(0, 1), src_size, true);
        let d = bounded_load_a(base + vec2<i32>(1, 1), src_size, true);
        return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
    }
    let edge = clamp(q + vec2<f32>(0.5), vec2<f32>(0.0), vec2<f32>(1.0))
        * clamp(src_size + vec2<f32>(0.5) - q, vec2<f32>(0.0), vec2<f32>(1.0));
    if (edge.x <= 0.0 || edge.y <= 0.0) {
        return 0.0;
    }
    let hi = max(src_size - vec2<f32>(0.5), vec2<f32>(0.5));
    let uv = clamp(q, vec2<f32>(0.5), hi) / vec2<f32>(textureDimensions(source));
    return textureSampleLevel(source, linear, uv, 0.0).a * edge.x * edge.y;
}

fn sample_zero_r8(q: vec2<f32>, used: vec2<f32>) -> f32 {
    let edge = clamp(q + vec2<f32>(0.5), vec2<f32>(0.0), vec2<f32>(1.0))
        * clamp(used + vec2<f32>(0.5) - q, vec2<f32>(0.0), vec2<f32>(1.0));
    if (edge.x <= 0.0 || edge.y <= 0.0) {
        return 0.0;
    }
    let hi = max(used - vec2<f32>(0.5), vec2<f32>(0.5));
    let uv = clamp(q, vec2<f32>(0.5), hi) / vec2<f32>(textureDimensions(source));
    return textureSampleLevel(source, linear, uv, 0.0).r * edge.x * edge.y;
}

@fragment
fn fs(@builtin(position) p: vec4<f32>) -> @location(0) vec4<f32> {
    let mode = u32(u.config.z + 0.5);
    if (mode == 2u) {
        let pad = u.mapping.z;
        let src_off = u.src_info.xy;
        let src_size = u.src_info.zw;
        let additive = u.mapping.w > 0.5;
        let lo = (p.xy - vec2<f32>(0.5)) * u.mapping.xy - vec2<f32>(pad) + src_off;
        let hi = (p.xy + vec2<f32>(0.5)) * u.mapping.xy - vec2<f32>(pad) + src_off;
        let x0 = max(0, i32(floor(lo.x)));
        let x1 = min(i32(src_size.x), i32(ceil(hi.x)));
        let y0 = max(0, i32(floor(lo.y)));
        let y1 = min(i32(src_size.y), i32(ceil(hi.y)));
        var sum = 0.0;
        for (var y = y0; y < y1; y = y + 1) {
            let wy = max(0.0, min(hi.y, f32(y + 1)) - max(lo.y, f32(y)));
            for (var x = x0; x < x1; x = x + 1) {
                let wx = max(0.0, min(hi.x, f32(x + 1)) - max(lo.x, f32(x)));
                var a = textureLoad(source, vec2<i32>(x, y), 0).a;
                if (additive) {
                    a = clamp(a, 0.0, 1.0);
                }
                sum = sum + a * wx * wy;
            }
        }
        return vec4<f32>(sum / (u.mapping.x * u.mapping.y), 0.0, 0.0, 1.0);
    }
    let tap_count = min(u32(u.config.w + 0.5), 128u);
    if (mode == 3u) {
        let pad = u.mapping.z;
        let src_off = u.src_info.xy;
        let src_size = u.src_info.zw;
        let additive = u.mapping.w > 0.5;
        let q = p.xy - vec2<f32>(pad) + src_off;
        var acc = sample_zero_rgba_a(q, src_size, additive) * u.taps[0].y;
        for (var tap = 1u; tap < tap_count; tap = tap + 1u) {
            let off = vec2<f32>(u.taps[tap].x, 0.0);
            acc = acc + (sample_zero_rgba_a(q + off, src_size, additive)
                + sample_zero_rgba_a(q - off, src_size, additive)) * u.taps[tap].y;
        }
        return vec4<f32>(acc, 0.0, 0.0, 1.0);
    }
    let axis = select(vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0), mode == 1u);
    let used = u.config.xy;
    var acc = sample_zero_r8(p.xy, used) * u.taps[0].y;
    for (var tap = 1u; tap < tap_count; tap = tap + 1u) {
        let off = axis * u.taps[tap].x;
        acc = acc + (sample_zero_r8(p.xy + off, used)
            + sample_zero_r8(p.xy - off, used)) * u.taps[tap].y;
    }
    return vec4<f32>(acc, 0.0, 0.0, 1.0);
}

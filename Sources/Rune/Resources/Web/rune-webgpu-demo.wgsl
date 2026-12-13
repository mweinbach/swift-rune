// Lab and Cursed Settings. Keep the intermediate passes in linear light
// and apply triangular 8-bit dither once, at the display boundary.
struct Draw {
    clip: vec4f,
    op: f32,
    hardware_srgb: f32,
    opacity: f32,
    pad: f32,
}
@group(0) @binding(0) var src: texture_2d<f32>;
@group(0) @binding(1) var dst: texture_2d<f32>;
@group(0) @binding(2) var<uniform> draw: Draw;

@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
    let xy = vec2f(f32((i << 1u) & 2u), f32(i & 2u));
    return vec4f(xy * 2.0 - 1.0, 0.0, 1.0);
}

fn pcg(v: u32) -> u32 {
    let s = v * 747796405u + 2891336453u;
    let w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return (w >> 22u) ^ w;
}
fn rand01(v: u32) -> f32 { return f32(pcg(v) >> 8u) / 16777216.0; }

fn linear(c: vec3f) -> vec3f {
    let high = pow((max(c, vec3f(0.0)) + 0.055) / 1.055, vec3f(2.4));
    return select(high, c / 12.92, c <= vec3f(0.04045));
}

@fragment fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    if (any(pos.xy < draw.clip.xy) || any(pos.xy >= draw.clip.zw)) { discard; }
    let p = vec2u(pos.xy);
    let c = textureLoad(src, p, 0);
    let a = saturate(c.a);
    let op = u32(draw.op);
    if (op <= 1u) {
        let ink = select(vec4f(0.0), vec4f(c.rgb, a), op == 0u);
        return textureLoad(dst, p, 0) * (1.0 - a) + ink;
    }
    if (op == 2u) { return vec4f(c.rgb / max(c.a, 1e-6), 1.0); }
    if (op == 3u) { return c; }
    if (op == 4u) { return mix(textureLoad(dst, p, 0), vec4f(linear(c.rgb), 1.0), draw.opacity); }

    let n = rand01(p.x + pcg(p.y)) + rand01(p.x * 7919u + pcg(p.y + 104729u)) - 1.0;
    let l = saturate(c.rgb);
    let s = select(1.055 * pow(l, vec3f(1.0 / 2.4)) - 0.055, 12.92 * l, l <= vec3f(0.0031308));
    let out = saturate(s + n / 255.0);
    return vec4f(select(out, linear(out), draw.hardware_srgb != 0.0), 1.0);
}

// Prepend rune-clip.wgsl. The shared header is the packed RenderInstance
// followed by destination and source rectangles and decoded fade stops.
struct Group {
    rect: vec4f, hole: vec4f, color: vec4f, pose: vec4f,
    params: vec4f, data: vec4f, clip: vec4f, fade: vec4u,
    destination: vec4f, source: vec4f, stops: vec4f,
};

struct DropShadowCompositeUniforms {
    reach: vec4<f32>,
    origin_meta: vec4<f32>,
    blur_map: array<vec4<f32>, 4>,
    blur_size: array<vec4<f32>, 4>,
    shadow_geo: array<vec4<f32>, 16>,
    shadow_color: array<vec4<f32>, 16>,
};

@group(0) @binding(0) var<uniform> u: Group;
@group(0) @binding(1) var images: texture_2d<f32>;
@group(0) @binding(2) var blur_sampler: sampler;
@group(0) @binding(3) var blur0: texture_2d<f32>;
@group(0) @binding(4) var blur1: texture_2d<f32>;
@group(0) @binding(5) var blur2: texture_2d<f32>;
@group(0) @binding(6) var blur3: texture_2d<f32>;
@group(0) @binding(7) var<uniform> ds: DropShadowCompositeUniforms;

@vertex fn vs(@builtin(vertex_index) vi: u32) -> @builtin(position) vec4f {
    let corner = vec2f(f32(vi & 1u), f32(vi >> 1u));
    let p = u.source.xy - ds.reach.xy + corner * (u.source.zw + ds.reach.xy + ds.reach.zw);
    let ndc = (p - u.destination.xy) / u.destination.zw * 2.0 - 1.0;
    return vec4f(ndc.x, -ndc.y, 0.0, 1.0);
}

fn ds_hole_alpha(p: vec2<f32>, h: vec4<f32>) -> f32 {
    if (h.w <= 0.0) { return 1.0; }
    return clamp((length(p - h.xy) - (h.z + h.w) * 0.5) / max(h.w - h.z, 1.0) + 0.5, 0.0, 1.0);
}

fn ds_texel(t: vec2<i32>, size: vec2<f32>, clamp_unit: bool) -> vec4<f32> {
    if (any(t < vec2<i32>(0)) || any(t >= vec2<i32>(size))) {
        return vec4<f32>(0.0);
    }
    let c = textureLoad(images, t, 0);
    return select(c, clamp(c, vec4<f32>(0.0), vec4<f32>(1.0)), clamp_unit);
}

fn ds_sample_sharp(p: vec2<f32>, span: vec2<f32>, clamp_unit: bool) -> vec4<f32> {
    if (p.x < 0.0 || p.y < 0.0 || p.x >= span.x || p.y >= span.y) {
        return vec4<f32>(0.0);
    }
    return ds_texel(vec2<i32>(floor(p)), span, clamp_unit);
}

fn ds_sample_sharp_alpha_bilinear(p: vec2<f32>, span: vec2<f32>, clamp_unit: bool) -> f32 {
    if (p.x <= -0.5 || p.y <= -0.5 || p.x >= span.x + 0.5 || p.y >= span.y + 0.5) {
        return 0.0;
    }
    let local = p - vec2<f32>(0.5);
    let base = floor(local);
    let f = local - base;
    let t0 = vec2<i32>(base);
    let a00 = ds_texel(t0, span, clamp_unit).a;
    let a10 = ds_texel(t0 + vec2<i32>(1, 0), span, clamp_unit).a;
    let a01 = ds_texel(t0 + vec2<i32>(0, 1), span, clamp_unit).a;
    let a11 = ds_texel(t0 + vec2<i32>(1, 1), span, clamp_unit).a;
    return mix(mix(a00, a10, f.x), mix(a01, a11, f.x), f.y);
}

fn ds_sample_blur(slot: u32, p: vec2<f32>, used: vec2<f32>) -> f32 {
    let edge = clamp(p + vec2<f32>(0.5), vec2<f32>(0.0), vec2<f32>(1.0))
        * clamp(used + vec2<f32>(0.5) - p, vec2<f32>(0.0), vec2<f32>(1.0));
    if (edge.x <= 0.0 || edge.y <= 0.0) {
        return 0.0;
    }
    let hi = max(used - vec2<f32>(0.5), vec2<f32>(0.5));
    let clamped = clamp(p, vec2<f32>(0.5), hi);
    if (slot == 0u) {
        let uv = clamped / vec2<f32>(textureDimensions(blur0));
        return textureSampleLevel(blur0, blur_sampler, uv, 0.0).r * edge.x * edge.y;
    } else if (slot == 1u) {
        let uv = clamped / vec2<f32>(textureDimensions(blur1));
        return textureSampleLevel(blur1, blur_sampler, uv, 0.0).r * edge.x * edge.y;
    } else if (slot == 2u) {
        let uv = clamped / vec2<f32>(textureDimensions(blur2));
        return textureSampleLevel(blur2, blur_sampler, uv, 0.0).r * edge.x * edge.y;
    } else {
        let uv = clamped / vec2<f32>(textureDimensions(blur3));
        return textureSampleLevel(blur3, blur_sampler, uv, 0.0).r * edge.x * edge.y;
    }
}

fn ds_sample_accum(p: vec2<f32>, used: vec2<f32>) -> vec4<f32> {
    let edge = clamp(p + vec2<f32>(0.5), vec2<f32>(0.0), vec2<f32>(1.0))
        * clamp(used + vec2<f32>(0.5) - p, vec2<f32>(0.0), vec2<f32>(1.0));
    if (edge.x <= 0.0 || edge.y <= 0.0) {
        return vec4<f32>(0.0);
    }
    let hi = max(used - vec2<f32>(0.5), vec2<f32>(0.5));
    let clamped = clamp(p, vec2<f32>(0.5), hi);
    let uv = clamped / vec2<f32>(textureDimensions(blur0));
    return textureSampleLevel(blur0, blur_sampler, uv, 0.0) * (edge.x * edge.y);
}

fn ds_eval_shadows(screen: vec2<f32>, rect_xy: vec2<f32>, span: vec2<f32>, additive: bool) -> vec4<f32> {
    let count = min(u32(ds.origin_meta.z + 0.5), 16u);
    var acc = vec4<f32>(0.0);
    for (var k = 0u; k < 16u; k = k + 1u) {
        if (k >= count) {
            break;
        }
        let geo = ds.shadow_geo[k];
        let col = ds.shadow_color[k];
        var sa = 0.0;
        if (geo.z < -0.5) {
            sa = ds_sample_sharp_alpha_bilinear(screen - geo.xy - rect_xy, span, additive);
        } else {
            let slot = min(u32(geo.z + 0.5), 3u);
            let bm = ds.blur_map[slot];
            let bs = ds.blur_size[slot].xy;
            let p_blur = (screen - ds.origin_meta.xy - geo.xy + vec2<f32>(bm.x)) * bm.yz;
            sa = ds_sample_blur(slot, p_blur, bs);
        }
        let sh = col * sa;
        acc = sh + acc * (1.0 - sh.a);
    }
    return acc;
}

@fragment fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    let screen = pos.xy + u.destination.xy;
    let additive = (u32(u.params.x) & 1u) != 0u;
    let mode = u32(ds.origin_meta.w + 0.5);
    if mode == 1u { return ds_eval_shadows(screen, u.source.xy, u.source.zw, additive); }
    let coverage = clip_alpha_stops(screen, u.clip, u.fade, u.stops.xy) *
        clamp(u.color.a, 0.0, 1.0) * ds_hole_alpha(screen, u.hole);
    if coverage <= 0.0 { discard; }
    var stack = vec4f(0.0);
    if mode == 2u {
        stack = ds_sample_accum(screen - ds.blur_map[0].xy, ds.blur_size[0].xy);
    } else {
        stack = ds_eval_shadows(screen, u.source.xy, u.source.zw, additive);
    }
    let sharp = ds_sample_sharp(screen - u.source.xy, u.source.zw, additive);
    return (sharp + stack * (1.0 - sharp.a)) * coverage;
}

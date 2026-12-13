// Swift Rune portable native surface uniforms use unpacked clip edges and radii.
struct Uniforms {
    viewport: vec4<f32>, node: vec4<f32>, image: vec4<f32>, radii: vec4<f32>,
    clip: vec4<f32>, fade: vec4<f32>, fadeOrigin: vec4<f32>, color: vec4<f32>, sampling: vec4<f32>, orient: vec4<f32>,
    widths: vec4<f32>, offsets: vec4<f32>, corners: vec4<f32>, hdr: vec4<f32>,
};
@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var plane0: texture_2d<f32>;
@group(0) @binding(2) var plane1: texture_2d<f32>;
@group(0) @binding(3) var filtering: sampler;
struct Out { @builtin(position) pos: vec4<f32> };
@vertex fn vs(@builtin(vertex_index) vi: u32) -> Out {
    let corner = vec2<f32>(f32(vi & 1u), f32(vi >> 1u));
    let p = u.node.xy + corner * u.node.zw;
    let local = p - u.viewport.zw;
    return Out(vec4<f32>(local.x / u.viewport.x * 2.0 - 1.0, 1.0 - local.y / u.viewport.y * 2.0, 0.0, 1.0));
}
fn safe_pow(x: f32, e: f32) -> f32 {
    if x <= 0.0 { return 0.0; }
    return pow(x, e);
}
fn srgb_decode(x: vec3<f32>) -> vec3<f32> {
    return select(pow((x + 0.055) / 1.055, vec3<f32>(2.4)), x / 12.92, x <= vec3<f32>(0.04045));
}
fn bt709_decode(x: vec3<f32>) -> vec3<f32> {
    return select(pow((x + 0.099) / 1.099, vec3<f32>(1.0 / 0.45)), x / 4.5, x < vec3<f32>(0.081));
}
// SMPTE ST 2084 (PQ) / ITU-R BT.2100 Table 4 constants.
const PQ_M1: f32 = 0.1593017578125;
const PQ_M2: f32 = 78.84375;
const PQ_C1: f32 = 0.8359375;
const PQ_C2: f32 = 18.8515625;
const PQ_C3: f32 = 18.6875;
// ITU-R BT.2408 diffuse white reference: 1.0 == 203 cd/m², PQ peak == 10000 cd/m².
const PQ_PEAK_OVER_SDR: f32 = 10000.0 / 203.0;
const SDR_OVER_PQ_PEAK: f32 = 203.0 / 10000.0;
// ITU-R BT.2100 Table 5 HLG constants; scale maps 75% HLG (1000 cd/m² OOTF, γ = 1.2) to 1.0.
const HLG_A: f32 = 0.17883277;
const HLG_B: f32 = 0.28466892;
const HLG_C: f32 = 0.55991073;
const HLG_PEAK_SCALE: f32 = 4.922419;

fn pq_eotf_scalar(e: f32) -> f32 {
    if e <= 0.0 { return 0.0; }
    if e >= 1.0 { return 1.0; }
    let p = safe_pow(e, 1.0 / PQ_M2);
    let num = max(p - PQ_C1, 0.0);
    let den = max(PQ_C2 - PQ_C3 * p, 1e-30);
    return safe_pow(num / den, 1.0 / PQ_M1);
}
fn pq_eotf_edr(v: vec3<f32>) -> vec3<f32> {
    let e = clamp(v, vec3<f32>(0.0), vec3<f32>(1.0));
    let p = pow(max(e, vec3<f32>(1e-30)), vec3<f32>(1.0 / PQ_M2));
    let num = max(p - PQ_C1, vec3<f32>(0.0));
    let den = max(PQ_C2 - PQ_C3 * p, vec3<f32>(1e-30));
    let y = select(pow(max(num / den, vec3<f32>(1e-30)), vec3<f32>(1.0 / PQ_M1)), vec3<f32>(0.0), num <= vec3<f32>(0.0));
    return select(select(y, vec3<f32>(1.0), e >= vec3<f32>(1.0)), vec3<f32>(0.0), e <= vec3<f32>(0.0)) * PQ_PEAK_OVER_SDR;
}
fn pq_inv_eotf_scalar(y: f32) -> f32 {
    if y <= 0.0 { return 0.0; }
    if y >= 1.0 { return 1.0; }
    let ym = safe_pow(y, PQ_M1);
    return safe_pow((PQ_C1 + PQ_C2 * ym) / (1.0 + PQ_C3 * ym), PQ_M2);
}
fn hlg_eotf_edr(v: vec3<f32>, color_flags: u32) -> vec3<f32> {
    let x = clamp(v, vec3<f32>(0.0), vec3<f32>(1.0));
    let lo = (x * x) * (1.0 / 3.0);
    let hi = (exp((x - HLG_C) / HLG_A) + HLG_B) * (1.0 / 12.0);
    let scene = select(hi, lo, x <= vec3<f32>(0.5));
    var w = vec3<f32>(0.2126, 0.7152, 0.0722);
    if (color_flags & 8u) != 0u {
        w = vec3<f32>(0.2627, 0.6780, 0.0593);
    } else if (color_flags & 2u) != 0u {
        w = vec3<f32>(0.22897456, 0.69173852, 0.07928691);
    }
    let ys = dot(w, scene);
    if ys <= 0.0 { return vec3<f32>(0.0); }
    return scene * (safe_pow(ys, 0.2) * HLG_PEAK_SCALE);
}
// ITU-R BT.2390-10 §5.4.1 Hermite spline EETF on max(r, g, b) in source linear gamut.
fn tone_map_bt2390(rgb: vec3<f32>) -> vec3<f32> {
    let c = max(rgb, vec3<f32>(0.0));
    let peak = max(c.r, max(c.g, c.b));
    if peak <= 0.0 { return vec3<f32>(0.0); }
    let content_edr = u.hdr.x;
    let target_edr = u.hdr.y;
    var mapped: f32;
    if content_edr <= target_edr {
        mapped = min(peak, target_edr);
    } else {
        let src_max_pq = u.hdr.z;
        let dst_max_pq = u.hdr.w;
        if src_max_pq <= 0.0 { return vec3<f32>(0.0); }
        let e_pq = pq_inv_eotf_scalar(min(peak * SDR_OVER_PQ_PEAK, 1.0));
        let e_norm = min(e_pq / src_max_pq, 1.0);
        let max_lum = dst_max_pq / src_max_pq;
        let ks = max(1.5 * max_lum - 0.5, 0.0);
        var e2 = e_norm;
        if e_norm > ks && ks < 1.0 {
            let t = (e_norm - ks) / (1.0 - ks);
            let t2 = t * t;
            let t3 = t2 * t;
            e2 = (2.0 * t3 - 3.0 * t2 + 1.0) * ks
                + (t3 - 2.0 * t2 + t) * (1.0 - ks)
                + (-2.0 * t3 + 3.0 * t2) * max_lum;
        }
        mapped = min(pq_eotf_scalar(e2 * src_max_pq) * PQ_PEAK_OVER_SDR, target_edr);
    }
    return c * (mapped / peak);
}
fn apply_gamut(c: vec3<f32>, color_flags: u32) -> vec3<f32> {
    if (color_flags & 8u) != 0u { return bt2020_to_srgb_linear(c); }
    if (color_flags & 2u) != 0u { return p3_to_srgb_linear(c); }
    return c;
}
fn linear(v: vec3<f32>, color_flags: u32) -> vec3<f32> {
    let mode = u32(max(u.color.z, 0.0) + 0.5);
    if mode == 2u && (color_flags & 10u) == 0u {
        return clamp(v, vec3<f32>(0.0), vec3<f32>(1.0));
    }
    var lin: vec3<f32>;
    if mode == 4u || mode == 5u {
        // Transfer::Linear: keep negative wide-gamut and > 1.0 EDR channels unclamped on linear targets.
        lin = v;
    } else {
        let x = clamp(v, vec3<f32>(0.0), vec3<f32>(1.0));
        if mode == 6u || mode == 7u {
            lin = tone_map_bt2390(pq_eotf_edr(x));
        } else if mode == 8u || mode == 9u {
            lin = tone_map_bt2390(hlg_eotf_edr(x, color_flags));
        } else if mode == 0u || mode == 2u {
            lin = srgb_decode(x);
        } else {
            lin = bt709_decode(x);
        }
    }
    lin = apply_gamut(lin, color_flags);
    if mode == 2u || mode == 3u || mode == 5u || mode == 7u || mode == 9u {
        return srgb_encode(lin);
    }
    return lin;
}
fn convert(a: vec4<f32>, chroma: vec4<f32>) -> vec4<f32> {
    let color_flags = u32(max(u.color.y, 0.0) + 0.5);
    let fmt = u32(max(u.color.x, 0.0) + 0.5);
    if fmt == 0u || fmt == 3u || fmt == 4u { return vec4<f32>(linear(a.rgb, color_flags) * a.a, a.a); }
    var y = a.r;
    let uv = chroma.rg;
    var c: vec2<f32>;
    if fmt == 1u {
        // 8-bit NV12 video range (Y: 16..235, CbCr: 128 ± 112).
        y = (y - 16.0 / 255.0) * (255.0 / 219.0);
        c = (uv - vec2<f32>(128.0 / 255.0)) * (255.0 / 224.0);
    } else if fmt == 2u {
        // 8-bit NV12 full range (Y: 0..255, CbCr: 128 ± 127.5).
        c = uv - vec2<f32>(128.0 / 255.0);
    } else {
        // P010 words occupy RG and BA byte pairs in filterable UNORM8 textures.
        let weights = vec2<f32>(255.0, 65280.0);
        y = dot(a.rg, weights);
        c = vec2<f32>(dot(chroma.rg, weights), dot(chroma.ba, weights)) - 32768.0;
        y = select(y / 65472.0, (y - 4096.0) / 56064.0, fmt == 5u);
        c /= select(65472.0, 57344.0, fmt == 5u);
    }
    var kr = 0.299; var kb = 0.114;
    if (color_flags & 4u) != 0u {
        kr = 0.2627; kb = 0.0593;
    } else if (color_flags & 1u) != 0u {
        kr = 0.2126; kb = 0.0722;
    }
    let r = y + 2.0 * (1.0 - kr) * c.y;
    let b = y + 2.0 * (1.0 - kb) * c.x;
    let g = (y - kr * r - kb * b) / (1.0 - kr - kb);
    return vec4<f32>(linear(vec3<f32>(r, g, b), color_flags), 1.0);
}
fn sample_linear(uv: vec2<f32>) -> vec4<f32> {
    return convert(textureSampleLevel(plane0, filtering, uv, 0.0), textureSampleLevel(plane1, filtering, uv, 0.0));
}
// Apple's continuous corner (crates/rune/src/shaders/clip.wgsl `sd_continuous` / `sd_rounded`).
@fragment fn fs(i: Out) -> @location(0) vec4<f32> {
    let p = i.pos.xy + u.viewport.zw;
    var local = p - u.image.xy;
    let unflipped = local / u.image.zw;
    if any(unflipped < vec2<f32>(0.0)) || any(unflipped >= vec2<f32>(1.0)) { discard; }
    // Mirror about the image centre: Fill crops stay centred and 1:1 texels stay exact.
    if u.sampling.w > 0.5 { local.x = u.image.z - local.x; }
    // Quarter turns and flips about the centre, into the buffer's (unrotated) image space.
    let m = mat2x2<f32>(u.orient.xz, u.orient.yw);
    let size = abs(u.orient.xz) * u.image.z + abs(u.orient.yw) * u.image.w;
    let buffer = m * (local - u.image.zw * 0.5) + size * 0.5;
    let uv = buffer / size;
    let coded = vec2<f32>(textureDimensions(plane0));
    let crop = select(abs(u.sampling.yz), coded, u.sampling.y == 0.0);
    var col: vec4<f32>;
    if u.sampling.x > 0.5 {
        // Integer device-pixel origin + pixel-centre positions: no interpolation, even at Retina 2x.
        let texel = vec2<i32>(u.fadeOrigin.zw) +
                    clamp(vec2<i32>(floor(buffer)), vec2(0), vec2<i32>(crop) - 1);
        col = convert(textureLoad(plane0, texel, 0), textureLoad(plane1, texel / 2, 0));
    } else {
        let ratio = u.sampling.yz / size;
        // Bounded area supersampling for large shrink ratios (up to 8x8 bilinear taps).
        // Convert each sample before accumulating so filtering is in linear light.
        let taps = vec2<i32>(clamp(ceil(ratio), vec2<f32>(1.0), vec2<f32>(8.0)));
        col = vec4<f32>(0.0);
        for (var y = 0; y < taps.y; y++) { for (var x = 0; x < taps.x; x++) {
            let offset = (vec2<f32>(f32(x)+0.5, f32(y)+0.5) / vec2<f32>(taps) - 0.5) / size;
            var coord = uv + offset;
            if any(crop != coded) {
                coord = (u.fadeOrigin.zw + clamp(coord * crop, vec2(0.5), crop - 0.5)) / coded;
            }
            if u.sampling.y <= 0.0 {
                let xy = vec2<i32>(clamp(floor(coord * coded), vec2(0.0), coded - 1.0));
                col += convert(textureLoad(plane0, xy, 0), textureLoad(plane1, xy / 2, 0));
            } else {
                col += sample_linear(coord);
            }
        }}
        col /= f32(taps.x * taps.y);
    }
    if (u32(u.color.y + 0.5) & 64u) != 0u {
        let mode = u32(u.color.z + 0.5);
        if mode == 2u || mode == 3u || mode == 5u || mode == 7u || mode == 9u {
            col = vec4(max(vec3(col.a) - col.rgb, vec3(0.0)), col.a);
        } else if col.a > 0.0 {
            let inverse = vec3(1.0) - srgb_encode(col.rgb / col.a);
            col = vec4(srgb_decode(inverse) * col.a, col.a);
        }
    }
    let half = u.node.zw * 0.5;
    let distance = sd_rounded(p - u.node.xy - half, half, u.radii);
    let hard = vec4(p - u.clip.xy, u.clip.zw - p);
    var mask = clamp(0.5 - distance, 0.0, 1.0);
    for (var edge = 0u; edge < 4u; edge++) {
        let w = u.widths[edge]; let offset = u.offsets[edge]; let d = hard[edge];
        var a = ramp(d, w);
        if offset >= 1.0 { a = ramp(d, 0.0); }
        else if offset > 0.0 { a = min(ramp(d, 0.0), ramp(d + offset * abs(w), w)); }
        mask *= a;
    }
    if any(u.corners != vec4(0.0)) {
        let extent = (u.clip.zw - u.clip.xy) * 0.5;
        mask *= clamp(0.5 - sd_rounded(p - u.clip.xy - extent, extent, u.corners), 0.0, 1.0);
    }
    if u.fade.z != 0.0 {
        let d = dot(p - u.fadeOrigin.xy, u.fade.xy) * u.fade.z;
        mask *= mix(u.fade.w, 1.0, clamp(d, 0.0, 1.0));
    }
    return col * (mask * u.color.w);
}

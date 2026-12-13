// crates/rune-render/src/{variant.rs,uber_wgsl.rs,shaders/*.wgsl}
/// Standalone compiler inputs exposed by RuneRender. Each shader uses the
/// full 128-byte vertex stride, including when only some fields are read.
private enum PinnedWGSL {
    static let rectFast = #"""
// Dedicated vertex + fragment shader for plain solid and circular-rounded `Kind::Rect` instances
// (with optional uniform border, optional feather `params.z`, and banded border rings `uv.z < 0`),
// excluding slanted rects, continuous superellipse corners (`radii < 0`), per-side border widths,
// soft clip fades, and rounded clip masks (`fade != 0`).
//
// Shares the uber pipeline layout (group 0) and vertex layout (`UBER_VERTEX_ATTRS`) so switching
// pipelines within a frame pass needs zero bind-group or vertex-buffer changes. Drops `sd_slanted`,
// `sd_continuous` (`atan2`), per-side inner SDF, `clip_alpha_stops` loops, `unpack_f16x2`, and all
// other primitive kinds while matching `shader.wgsl` (including `border_over` and direct-byte
// `flat_fill` rounding) bit-for-bit.

struct Globals {
    viewport: vec2<f32>,
    pad: vec2<f32>,
    flags: vec4<f32>,
};

@group(0) @binding(0) var<uniform> g: Globals;
@group(0) @binding(3) var<uniform> projection: vec4<f32>;

struct In {
    @builtin(vertex_index) vi: u32,
    @location(0) rect: vec4<f32>,
    @location(1) radii: vec4<f32>,
    @location(2) fill: vec4<f32>,
    @location(3) border: vec4<f32>,
    @location(4) params: vec4<f32>,
    @location(5) uv: vec4<f32>,
    @location(6) clip: vec4<f32>,
};

struct Out {
    @builtin(position) pos: vec4<f32>,
    // `center` (`rect.xy + half`) in `.xy` and `half` (`rect.zw * 0.5`) in `.zw`.
    @location(0) @interpolate(flat) center_half: vec4<f32>,
    // Non-negative circular corner radii clamped to `min(half.x, half.y)`.
    @location(1) @interpolate(flat) radii: vec4<f32>,
    @location(2) @interpolate(flat) fill: vec4<f32>,
    @location(3) @interpolate(flat) border: vec4<f32>,
    // `.x` = `bw`, `.y` = `1.0` when `any(i.radii != 0)` before clamping (`border_over` `shrink`),
    // `.z` = `max(params.z, 0.5) * 2.0` (`soft * 2.0`), `.w` = `clamp(params.w, 1e-6, 1.0)`.
    @location(4) @interpolate(flat) params: vec4<f32>,
    @location(5) @interpolate(flat) clip: vec4<f32>,
};

@vertex
fn vs(i: In) -> Out {
    let corner = vec2<f32>(f32(i.vi & 1u), f32(i.vi >> 1u));
    let grow = 1.0 + i.params.z * 2.0;
    var lo = i.rect.xy - vec2<f32>(grow);
    var hi = lo + (i.rect.zw + vec2<f32>(2.0 * grow));
    if (i.uv.z < 0.0) {
        lo = max(lo, i.rect.xy + i.uv.xy);
        hi = max(min(hi, i.rect.xy + vec2<f32>(-i.uv.z, i.uv.w)), lo);
    }
    let clip_finite = all((bitcast<vec4<u32>>(i.clip) & vec4<u32>(0x7F800000u)) < vec4<u32>(0x71000000u));
    let quad_finite = all((bitcast<vec4<u32>>(vec4<f32>(lo, hi)) & vec4<u32>(0x7F800000u)) < vec4<u32>(0x7F800000u));
    if (clip_finite && quad_finite) {
        if (i.clip.z <= i.clip.x || i.clip.w <= i.clip.y) {
            hi = lo;
        } else {
            lo = max(lo, i.clip.xy - vec2<f32>(1.0));
            hi = min(hi, i.clip.zw + vec2<f32>(1.0));
            if (hi.x <= lo.x || hi.y <= lo.y) {
                hi = lo;
            }
        }
    }
    let screen = select(lo, hi, corner > vec2<f32>(0.5));
    let size_px = select(g.viewport, projection.zw, projection.z > 0.0);
    let local = screen - projection.xy;

    let half = i.rect.zw * 0.5;
    let shrink = select(0.0, 1.0, any(i.radii != vec4<f32>(0.0)));
    var o: Out;
    o.pos = vec4<f32>(local.x / size_px.x * 2.0 - 1.0, 1.0 - local.y / size_px.y * 2.0, 0.0, 1.0);
    o.center_half = vec4<f32>(i.rect.xy + half, half);
    o.radii = min(i.radii, vec4<f32>(min(half.x, half.y)));
    o.fill = i.fill;
    o.border = i.border;
    o.params = vec4<f32>(i.params.x, shrink, max(i.params.z, 0.5) * 2.0, clamp(i.params.w, 1e-6, 1.0));
    o.clip = i.clip;
    return o;
}

fn sd_rounded_fast(p: vec2<f32>, half: vec2<f32>, radii: vec4<f32>) -> f32 {
    var r = radii.x;
    if (p.x > 0.0) {
        r = select(radii.y, radii.z, p.y > 0.0);
    } else {
        r = select(radii.x, radii.w, p.y > 0.0);
    }
    let q = abs(p) - half + vec2<f32>(r);
    return min(max(q.x, q.y), 0.0) + length(max(q, vec2<f32>(0.0))) - r;
}

@fragment
fn fs(i: Out) -> @location(0) vec4<f32> {
    let screen = i.pos.xy + projection.xy;
    var clip_a = 0.0;
    if (i.clip.z > i.clip.x && i.clip.w > i.clip.y) {
        let hard = vec4<f32>(screen - i.clip.xy, i.clip.zw - screen);
        clip_a = clamp(hard.x + 0.5, 0.0, 1.0)
            * clamp(hard.y + 0.5, 0.0, 1.0)
            * clamp(hard.z + 0.5, 0.0, 1.0)
            * clamp(hard.w + 0.5, 0.0, 1.0);
    }
    if (clip_a <= 0.0) {
        return vec4<f32>(0.0);
    }
    let d = sd_rounded_fast(screen - i.center_half.xy, i.center_half.zw, i.radii);
    let soft2 = i.params.z;
    let bw = i.params.x;
    var col: vec4<f32>;
    if (bw > 0.0) {
        let cov = clamp(0.5 - d / soft2, 0.0, 1.0);
        let ring = max(cov - clamp(0.5 - (d + bw) / soft2, 0.0, 1.0), 0.0);
        let hide = clamp(i.border.a / i.params.w, 0.0, 1.0);
        let under = clamp(0.5 - (d + select(0.0, bw * 0.5, i.params.y > 0.5 && hide > 0.999)) / soft2, 0.0, 1.0);
        col = i.border * ring + i.fill * (under * (1.0 - hide * ring));
    } else {
        col = i.fill * clamp(0.5 - d / soft2, 0.0, 1.0);
    }
    let source = col * clip_a;
    if (g.flags.y > 0.5 && projection.z == 0.0 && bw == 0.0 && i.fill.a > 0.0 && i.fill.a < 1.0) {
        return round(clamp(source, vec4<f32>(0.0), vec4<f32>(1.0)) * 255.0) / 255.0;
    }
    return source;
}

"""#
    static let rectOpaque = #"""
// Ultra-tiny vertex + fragment shader for integer-aligned, fully opaque (`fill.a == 1.0`),
// unrounded (`radii == 0`), borderless (`border == 0`, `params.x == 0`), non-feathered
// (`params.z == 0`), plain (`uv == 0`), hard-clipped (`fade == 0`) `Kind::Rect` instances drawn
// with `blend: None` (write-only 4 B/px instead of 8 B/px RMW).
//
// Shares the uber pipeline layout (group 0) and vertex layout (`UBER_VERTEX_ATTRS`) so switching
// pipelines within a frame pass needs zero bind-group or vertex-buffer changes. Emits the exact
// integer intersection `rect ∩ clip` with zero ±1 px AA apron so every rasterized fragment has
// coverage 1.0 and clip alpha 1.0, matching `shader.wgsl`'s output (`i.fill`) bit-for-bit.

struct Globals {
    viewport: vec2<f32>,
    pad: vec2<f32>,
    flags: vec4<f32>,
};

@group(0) @binding(0) var<uniform> g: Globals;
@group(0) @binding(3) var<uniform> projection: vec4<f32>;

struct In {
    @builtin(vertex_index) vi: u32,
    @location(0) rect: vec4<f32>,
    @location(2) fill: vec4<f32>,
    @location(6) clip: vec4<f32>,
};

struct Out {
    @builtin(position) pos: vec4<f32>,
    @location(0) @interpolate(flat) fill: vec4<f32>,
};

@vertex
fn vs(i: In) -> Out {
    let corner = vec2<f32>(f32(i.vi & 1u), f32(i.vi >> 1u));
    let size_px = select(g.viewport, projection.zw, projection.z > 0.0);
    var lo = max(i.rect.xy, i.clip.xy) - projection.xy;
    var hi = min(i.rect.xy + i.rect.zw, i.clip.zw) - projection.xy;
    lo = max(lo, vec2<f32>(0.0));
    hi = min(hi, ceil(size_px));
    if (i.clip.z <= i.clip.x || i.clip.w <= i.clip.y || hi.x <= lo.x || hi.y <= lo.y || size_px.x <= 0.0 || size_px.y <= 0.0) {
        hi = lo;
    }
    let local = select(lo, hi, corner > vec2<f32>(0.5));
    let safe_size = max(size_px, vec2<f32>(1.0));
    var o: Out;
    o.pos = vec4<f32>(local.x / safe_size.x * 2.0 - 1.0, 1.0 - local.y / safe_size.y * 2.0, 0.0, 1.0);
    o.fill = i.fill;
    return o;
}

@fragment
fn fs(i: Out) -> @location(0) vec4<f32> {
    return i.fill;
}

"""#
    static let imageFast = #"""
// Specialized vertex + fragment shader for clamped, premultiplied, linear-filtered sRGB
// `Kind::Image` instances with non-negative (circular or square) corners, no soft clip fade
// (`fade.xyz == 0`), and absent or non-negative circular clip radii (`fade.w`).
//
// Shares the uber pipeline layout (group 0) and vertex layout (`UBER_VERTEX_ATTRS`) so switching
// pipelines within a frame pass needs zero bind-group or vertex-buffer changes. Drops all other
// primitive kinds, `outline.wgsl`, continuous corners (`atan2`), wrap modulo (`%`), 4-tap
// straight-alpha `textureLoad`, Display P3 matrix conversion, and scroll-fade decoding to keep
// fragment VGPR count minimal and wave occupancy high on mobile TBDR GPUs (e.g. Adreno).

struct Globals {
    viewport: vec2<f32>,
    pad: vec2<f32>,
    flags: vec4<f32>,
};

@group(0) @binding(0) var<uniform> g: Globals;
@group(0) @binding(2) var images: texture_2d<f32>;
@group(0) @binding(3) var<uniform> projection: vec4<f32>;
@group(0) @binding(4) var image_sampler: sampler;
// Plain `Rgba8Unorm` alias of the image atlas (sRGB-encoded bytes; active when `g.pad.x > 0.5`).
@group(0) @binding(6) var images_plain: texture_2d<f32>;

struct In {
    @builtin(vertex_index) vi: u32,
    @location(0) rect: vec4<f32>,
    @location(1) radii: vec4<f32>,
    @location(2) fill: vec4<f32>,
    @location(4) params: vec4<f32>,
    @location(5) uv: vec4<f32>,
    @location(6) clip: vec4<f32>,
    @location(7) fade: vec4<u32>,
};

struct Out {
    @builtin(position) pos: vec4<f32>,
    // `rect.xy` (origin) in `.xy` and `half.xy` (`rect.zw * 0.5`) in `.zw`.
    @location(0) @interpolate(flat) rect_half: vec4<f32>,
    // Corner radii already clamped to `min(half.x, half.y)`.
    @location(1) @interpolate(flat) radii: vec4<f32>,
    // Clamped texel-centre bounds `[lo.x + 0.5, lo.y + 0.5, hi.x + 0.5, hi.y + 0.5]`.
    @location(2) @interpolate(flat) uv_bounds: vec4<f32>,
    // Texel origin `lo_f` in `.xy` and source span `i.uv.zw` in `.zw`.
    @location(3) @interpolate(flat) uv_xform: vec4<f32>,
    @location(4) @interpolate(flat) clip: vec4<f32>,
    // Unpacked non-negative clip corner radii clamped to clip half-size (valid when `img_meta.y > 0.5`).
    @location(5) @interpolate(flat) clip_radii: vec4<f32>,
    // `.x` = `fill.a` (opacity), `.y` = `1.0` when `fade.w != 0u` (rounded clip active),
    // `.z` = `1.0` when `IMAGE_FLAG_OPAQUE` (bit 128) is set on `params.z`.
    @location(6) @interpolate(flat) img_meta: vec3<f32>,
};

fn unpack_clip_radii_pos(w: u32) -> vec4<f32> {
    if (w == 0u) { return vec4<f32>(0.0); }
    if ((w & 0x60000000u) != 0x60000000u) {
        return vec4<f32>(bitcast<f32>(w));
    }
    let step = select(0.5, 2.0, (w & 0x10000000u) != 0u);
    return vec4<f32>(
        f32(w & 0x7fu),
        f32((w >> 7u) & 0x7fu),
        f32((w >> 14u) & 0x7fu),
        f32((w >> 21u) & 0x7fu),
    ) * step;
}

@vertex
fn vs(i: In) -> Out {
    let corner = vec2<f32>(f32(i.vi & 1u), f32(i.vi >> 1u));
    var lo = i.rect.xy - vec2<f32>(1.0);
    var hi = lo + (i.rect.zw + vec2<f32>(2.0));
    // Clip the axis-aligned quad against `i.clip` (±1 px AA apron); `fs` derives UVs from `i.pos.xy`.
    let clip_finite = all((bitcast<vec4<u32>>(i.clip) & vec4<u32>(0x7F800000u)) < vec4<u32>(0x71000000u));
    let quad_finite = all((bitcast<vec4<u32>>(vec4<f32>(lo, hi)) & vec4<u32>(0x7F800000u)) < vec4<u32>(0x7F800000u));
    if (clip_finite && quad_finite) {
        if (i.clip.z <= i.clip.x || i.clip.w <= i.clip.y) {
            hi = lo;
        } else {
            lo = max(lo, i.clip.xy - vec2<f32>(1.0));
            hi = min(hi, i.clip.zw + vec2<f32>(1.0));
            if (hi.x <= lo.x || hi.y <= lo.y) {
                hi = lo;
            }
        }
    }
    let screen = select(lo, hi, corner > vec2<f32>(0.5));
    let size_px = select(g.viewport, projection.zw, projection.z > 0.0);
    let local = screen - projection.xy;

    let half = i.rect.zw * 0.5;
    let lo_i = vec2<i32>(i.uv.xy);
    let hi_i = max(lo_i + vec2<i32>(i.uv.zw) - vec2<i32>(1), lo_i);
    let lo_f = vec2<f32>(lo_i);
    let hi_f = vec2<f32>(hi_i);

    var clip_r = vec4<f32>(0.0);
    var has_clip_r = 0.0;
    if (i.fade.w != 0u) {
        let ch = max((i.clip.zw - i.clip.xy) * 0.5, vec2<f32>(0.0));
        clip_r = min(unpack_clip_radii_pos(i.fade.w), vec4<f32>(min(ch.x, ch.y)));
        has_clip_r = 1.0;
    }

    let is_opaque = select(0.0, 1.0, (u32(max(i.params.z, 0.0) + 0.5) & 128u) != 0u);

    var o: Out;
    o.pos = vec4<f32>(local.x / size_px.x * 2.0 - 1.0, 1.0 - local.y / size_px.y * 2.0, 0.0, 1.0);
    o.rect_half = vec4<f32>(i.rect.xy, half);
    o.radii = min(i.radii, vec4<f32>(min(half.x, half.y)));
    o.uv_bounds = vec4<f32>(lo_f + vec2<f32>(0.5), hi_f + vec2<f32>(0.5));
    o.uv_xform = vec4<f32>(lo_f, i.uv.zw);
    o.clip = i.clip;
    o.clip_radii = clip_r;
    o.img_meta = vec3<f32>(i.fill.a, has_clip_r, is_opaque);
    return o;
}

fn sd_rounded_clamped(p: vec2<f32>, half: vec2<f32>, radii: vec4<f32>) -> f32 {
    var r = radii.x;
    if (p.x > 0.0) {
        r = select(radii.y, radii.z, p.y > 0.0);
    } else {
        r = select(radii.x, radii.w, p.y > 0.0);
    }
    let q = abs(p) - half + vec2<f32>(r);
    if (q.x <= 0.0 && q.y <= 0.0) {
        return max(q.x, q.y) - r;
    }
    return min(max(q.x, q.y), 0.0) + length(max(q, vec2<f32>(0.0))) - r;
}

fn srgb_encode(x: vec3<f32>) -> vec3<f32> {
    let v = clamp(x, vec3<f32>(0.0), vec3<f32>(1.0));
    return select(1.055 * pow(v, vec3<f32>(1.0 / 2.4)) - 0.055, v * 12.92, v <= vec3<f32>(0.0031308));
}

fn image_texel_srgb(t: vec2<i32>) -> vec4<f32> {
    if (g.pad.x > 0.5) {
        let e = textureLoad(images_plain, t, 0);
        if (e.a <= 0.0) {
            return vec4<f32>(0.0);
        }
        if (e.a >= 1.0) {
            return e;
        }
    }
    let c = textureLoad(images, t, 0);
    if (c.a <= 0.0) {
        return vec4<f32>(0.0);
    }
    let lin = select(c.rgb / c.a, c.rgb, c.a >= 1.0);
    return vec4<f32>(srgb_encode(lin) * c.a, c.a);
}

@fragment
fn fs(i: Out) -> @location(0) vec4<f32> {
    let screen = i.pos.xy + projection.xy;
    let d = sd_rounded_clamped(screen - (i.rect_half.xy + i.rect_half.zw), i.rect_half.zw, i.radii);
    let cov = clamp(0.5 - d, 0.0, 1.0);
    if (cov <= 0.0 || !(i.clip.z > i.clip.x && i.clip.w > i.clip.y)) {
        return vec4<f32>(0.0);
    }
    let hard = clamp(vec4<f32>(screen - i.clip.xy, i.clip.zw - screen) + vec4<f32>(0.5), vec4<f32>(0.0), vec4<f32>(1.0));
    var alpha = (hard.x * hard.y) * (hard.z * hard.w);
    if (i.img_meta.y > 0.5) {
        let ch = (i.clip.zw - i.clip.xy) * 0.5;
        alpha *= clamp(0.5 - sd_rounded_clamped(screen - i.clip.xy - ch, ch, i.clip_radii), 0.0, 1.0);
    }
    if (alpha <= 0.0) {
        return vec4<f32>(0.0);
    }
    // Match `shader.wgsl`'s `(screen - rect.xy) * uv.zw / rect.zw` operation order bit-for-bit.
    let uv_pos = (screen - i.rect_half.xy) * i.uv_xform.zw / (i.rect_half.zw * 2.0);
    var col: vec4<f32>;
    if (g.flags.x > 0.5) {
        if (i.img_meta.z > 0.5 && g.pad.x > 0.5) {
            // Verified opaque premultiplied sRGB image: 1 hardware bilinear tap via `images_plain`.
            let tex_dim = vec2<f32>(textureDimensions(images, 0));
            let sample_uv = clamp(i.uv_xform.xy + uv_pos, i.uv_bounds.xy, i.uv_bounds.zw) / tex_dim;
            col = textureSampleLevel(images_plain, image_sampler, sample_uv, 0.0);
        } else {
            // Translucent premultiplied sRGB (or backend without plain alias): 4-tap premul sRGB.
            let lo = vec2<i32>(i.uv_xform.xy);
            let hi = vec2<i32>(i.uv_bounds.zw - vec2<f32>(0.5));
            let local = uv_pos - vec2<f32>(0.5);
            let base = floor(local);
            let f = local - base;
            let t0 = clamp(lo + vec2<i32>(base), lo, hi);
            let t1 = clamp(lo + vec2<i32>(base) + vec2<i32>(1, 1), lo, hi);
            col = mix(
                mix(image_texel_srgb(t0), image_texel_srgb(vec2<i32>(t1.x, t0.y)), f.x),
                mix(image_texel_srgb(vec2<i32>(t0.x, t1.y)), image_texel_srgb(t1), f.x),
                f.y,
            );
        }
    } else {
        let tex_dim = vec2<f32>(textureDimensions(images, 0));
        let sample_uv = clamp(i.uv_xform.xy + uv_pos, i.uv_bounds.xy, i.uv_bounds.zw) / tex_dim;
        col = textureSampleLevel(images, image_sampler, sample_uv, 0.0);
    }
    return (col * (i.img_meta.x * cov)) * alpha;
}

"""#
    static let glyphLcdAtlas = "enable dual_source_blending;\n" + CLIP_WGSL + "\n" + #"""
// Specialized outline-free dual-source LCD atlas glyph shader for the wide `128 B` stream.
//
// Assembled by `uber_wgsl::glyph_lcd_atlas()` with `enable dual_source_blending;` and `clip.wgsl`
// prepended ahead of this body. Shares the uber pipeline's group 0 bind layout and `128 B`
// `Instance` vertex layout (`UBER_VERTEX_ATTRS`), so switching between uber/pinned pipelines and
// this LCD atlas pipeline inside a frame pass needs zero bind-group or vertex-buffer changes.
// Drops `outline.wgsl` curve loops and all non-glyph primitive kinds for short ClearType runs,
// retained-pose scrolls, and compact-build fallback frames.

struct Globals {
    viewport: vec2<f32>,
    pad: vec2<f32>,
    flags: vec4<f32>,
};

@group(0) @binding(0) var<uniform> g: Globals;
@group(0) @binding(1) var atlas: texture_2d<f32>;
@group(0) @binding(3) var<uniform> projection: vec4<f32>;

struct In {
    @builtin(vertex_index) vi: u32,
    @location(0) rect: vec4<f32>,
    @location(2) fill: vec4<f32>,
    @location(4) params: vec4<f32>,
    @location(5) uv: vec4<f32>,
    @location(6) clip: vec4<f32>,
    @location(7) fade: vec4<u32>,
};

struct Out {
    @builtin(position) pos: vec4<f32>,
    // `rect.xy` in `.xy` and atlas texel origin `uv.xy` in `.zw`.
    @location(0) @interpolate(flat) rect_uv: vec4<f32>,
    @location(1) @interpolate(flat) fill: vec4<f32>,
    @location(2) @interpolate(flat) clip: vec4<f32>,
    @location(3) @interpolate(flat) gamma: f32,
    @location(4) @interpolate(flat) fade: vec4<u32>,
};

struct DualOut {
    @location(0) @blend_src(0) color: vec4<f32>,
    @location(0) @blend_src(1) blend: vec4<f32>,
};

@vertex
fn vs_glyph_lcd_atlas(i: In) -> Out {
    let corner = vec2<f32>(f32(i.vi & 1u), f32(i.vi >> 1u));
    var lo = i.rect.xy;
    var hi = lo + i.rect.zw;
    // Match `shader.wgsl`'s `base_vs` axis-aligned clip clamp (±1 px AA apron, `grow = 0.0`).
    let clip_finite = all((bitcast<vec4<u32>>(i.clip) & vec4<u32>(0x7F800000u)) < vec4<u32>(0x71000000u));
    let quad_finite = all((bitcast<vec4<u32>>(vec4<f32>(lo, hi)) & vec4<u32>(0x7F800000u)) < vec4<u32>(0x7F800000u));
    if (clip_finite && quad_finite) {
        if (i.clip.z <= i.clip.x || i.clip.w <= i.clip.y) {
            hi = lo;
        } else {
            lo = max(lo, i.clip.xy - vec2<f32>(1.0));
            hi = min(hi, i.clip.zw + vec2<f32>(1.0));
            if (hi.x <= lo.x || hi.y <= lo.y) {
                hi = lo;
            }
        }
    }
    let screen = select(lo, hi, corner > vec2<f32>(0.5));
    let size_px = select(g.viewport, projection.zw, projection.z > 0.0);
    let local = screen - projection.xy;

    var o: Out;
    o.pos = vec4<f32>(local.x / size_px.x * 2.0 - 1.0, 1.0 - local.y / size_px.y * 2.0, 0.0, 1.0);
    o.rect_uv = vec4<f32>(i.rect.xy, i.uv.xy);
    o.fill = i.fill;
    o.clip = i.clip;
    o.gamma = i.params.w;
    o.fade = i.fade;
    return o;
}

fn lcd_atlas_clip_alpha(screen: vec2<f32>, clip: vec4<f32>, fade: vec4<u32>) -> f32 {
    if ((fade.x | fade.y | fade.z | fade.w) == 0u) {
        if (clip.z > clip.x && clip.w > clip.y) {
            let hard = vec4<f32>(screen - clip.xy, clip.zw - screen);
            return clamp(hard.x + 0.5, 0.0, 1.0)
                * clamp(hard.y + 0.5, 0.0, 1.0)
                * clamp(hard.z + 0.5, 0.0, 1.0)
                * clamp(hard.w + 0.5, 0.0, 1.0);
        }
        return 0.0;
    }
    return clip_alpha_stops(screen, clip, fade, g.flags.zw);
}

@fragment
fn fs_glyph_lcd_atlas(i: Out) -> DualOut {
    let screen = i.pos.xy + projection.xy;
    let p = floor(screen - i.rect_uv.xy);
    let t = vec2<i32>(i.rect_uv.zw) + vec2<i32>(i32(p.x) * 3, i32(p.y));
    let cov = vec3<f32>(
        textureLoad(atlas, t, 0).r,
        textureLoad(atlas, t + vec2<i32>(1, 0), 0).r,
        textureLoad(atlas, t + vec2<i32>(2, 0), 0).r,
    );
    let raw_mean = (cov.x + cov.y + cov.z) / 3.0;
    var mean = raw_mean;
    if (i.gamma != 1.0) {
        mean = pow(raw_mean, i.gamma);
    }
    if (mean < 1.0e-5) {
        return DualOut(vec4<f32>(0.0), vec4<f32>(0.0));
    }
    var cov_g = cov;
    if (i.gamma != 1.0) {
        cov_g = pow(cov, vec3<f32>(i.gamma));
    }
    // Match `shader.wgsl` + `variant.rs` `DUAL_ENTRY` operation-for-operation so f32 rounding
    // stays 0-LSB bit-identical to the monolithic dual-source uber shader.
    let col = i.fill * mean;
    let c = col * lcd_atlas_clip_alpha(screen, i.clip, i.fade);
    let k = cov_g / mean;
    return DualOut(vec4<f32>(c.rgb * k, c.a), vec4<f32>(c.a * k, c.a));
}

"""#
}

public func rectFastWgsl() -> String { PinnedWGSL.rectFast }
public func rectOpaqueWgsl() -> String { PinnedWGSL.rectOpaque }
public func imageFastWgsl() -> String { PinnedWGSL.imageFast }
public func glyphLcdAtlasWgsl() -> String { PinnedWGSL.glyphLcdAtlas }

// Prepend rune-clip.wgsl. Instance fields retain the same layout as RenderInstance.
struct Group {
    rect: vec4f, hole: vec4f, color: vec4f, pose: vec4f,
    params: vec4f, data: vec4f, clip: vec4f, fade: vec4u,
    destination: vec4f, source: vec4f, stops: vec4f,
    inv0: vec4f, inv1: vec4f, inv2: vec4f,
    filterData: array<vec4f, 10>,
};
@group(0) @binding(0) var<uniform> u: Group;
@group(0) @binding(1) var image: texture_2d<f32>;
@group(0) @binding(2) var sampling: sampler;

fn rotate(p: vec2f, angle: f32) -> vec2f {
    let v = p - u.pose.zw;
    return u.pose.zw + vec2f(cos(angle)*v.x - sin(angle)*v.y, sin(angle)*v.x + cos(angle)*v.y);
}

@vertex fn vs(@builtin(vertex_index) vi: u32) -> @builtin(position) vec4f {
    let corner = vec2f(f32(vi & 1u), f32(vi >> 1u));
    var fringe = u.source.zw / vec2f(textureDimensions(image));
    if u.stops.z == 6.0 { fringe += u.filterData[2].xy; }
    var p = u.source.xy - fringe + corner * (u.source.zw + 2.0 * fringe);
    if u.params.y == 13.0 {
        p = u.rect.xy - 1.0 + corner * (u.rect.zw + 2.0);
    } else if u.inv0.w > 0.0 {
        let q = vec3f(p, 1.0);
        let xy = vec2f(dot(u.pose.xy, p), dot(u.pose.zw, p)) + u.data.xy;
        let w = select(1.0, dot(u.color.xyz, q), u.params.w == 5.0);
        let ndc = (xy - w * u.destination.xy) / u.destination.zw * 2.0 - w;
        return vec4f(ndc.x, -ndc.y, 0.0, w);
    } else if u.pose.y != 0.0 {
        p = rotate(p, u.pose.y);
    }
    let ndc = (p - u.destination.xy) / u.destination.zw * 2.0 - 1.0;
    return vec4f(ndc.x, -ndc.y, 0.0, 1.0);
}

fn maskStop(i: u32) -> vec2f {
    let pair = u.filterData[2u + i / 2u];
    return select(pair.xy, pair.zw, (i & 1u) != 0u);
}
fn maskAlpha(pos: vec2f) -> f32 {
    let count = u32(clamp(u.filterData[1].x, 0.0, 16.0));
    if count == 0u { return 1.0; }
    let t = 0.5 + dot(pos - u.filterData[0].xy, u.filterData[0].zw);
    var prev = maskStop(0u);
    if t < prev.x { return prev.y; }
    for (var i = 1u; i < count; i++) {
        let next = maskStop(i);
        if t < next.x {
            let span = next.x - prev.x;
            let f = select(0.0, clamp((t - prev.x) / max(span, 1e-6), 0.0, 1.0), span > 1e-6);
            return mix(prev.y, next.y, f);
        }
        prev = next;
    }
    return prev.y;
}

fn filteredBackdrop(color: vec4f) -> vec4f {
    var straight = vec4f(0.0);
    if color.a > 1e-6 {
        var rgb = color.rgb / color.a;
        if u.stops.w == 0.0 {
            let v = abs(rgb);
            let encoded = 1.055 * pow(max(v, vec3f(1e-6)), vec3f(1.0 / 2.4)) - 0.055;
            rgb = sign(rgb) * select(encoded, 12.92 * v, v <= vec3f(0.0031308));
        }
        straight = vec4f(rgb, clamp(color.a, 0.0, 1.0));
    }
    let c = clamp(vec4f(dot(u.filterData[0], straight), dot(u.filterData[1], straight),
                       dot(u.filterData[2], straight), dot(u.filterData[3], straight))
                       + u.filterData[4], vec4f(0.0), vec4f(1.0));
    var rgb = c.rgb;
    if u.stops.w == 0.0 {
        let decoded = pow((rgb + 0.055) / 1.055, vec3f(2.4));
        rgb = select(decoded, rgb / 12.92, rgb <= vec3f(0.04045));
    }
    return vec4f(rgb * c.a, c.a);
}

fn shutterSample(p: vec2f, size: vec2f) -> vec4f {
    let edge = clamp(min(p, size-p) + 0.5, vec2f(0.0), vec2f(1.0));
    var value = textureSampleLevel(image, sampling, p / size, 0.0);
    if (u32(u.params.x) & 1u) != 0u { value = clamp(value, vec4f(0.0), vec4f(1.0)); }
    return value * edge.x * edge.y;
}
fn motionColor(pos: vec2f) -> vec4f {
    let d = pos - u.filterData[0].xy;
    var v = u.filterData[0].zw + vec2f(dot(d, u.filterData[1].xy), dot(d, u.filterData[1].zw));
    var len = length(v);
    let radius = u.filterData[2].z;
    if len > radius { v *= radius / len; len = radius; }
    let pixel = pos - u.source.xy;
    if len < 0.25 { return shutterSample(pixel, u.source.zw); }
    let count = clamp(u32(ceil(len)), 3u, 64u);
    var sum = vec4f(0.0);
    var weights = 0.0;
    for (var i = 0u; i < count; i++) {
        let t = (f32(i) + 0.5) / f32(count) - 0.5;
        let w = select(1.0, 0.5 * (1.0 + cos(6.28318530718 * t)), u.filterData[2].w > 0.5);
        sum += shutterSample(pixel - v * t, u.source.zw) * w;
        weights += w;
    }
    return sum / max(weights, 1e-4);
}

fn scrollSample(pos: vec2f) -> vec4f {
    var bounds = u.filterData[0];
    if u.filterData[7].x > 0.0 {
        let crop = select(u.filterData[5], u.filterData[6], u.stops.z < 0.0);
        bounds = vec4f(max(bounds.xy, crop.xy), min(bounds.zw, crop.zw));
    }
    let p = clamp(pos, bounds.xy + 0.5, max(bounds.xy + 0.5, bounds.zw - 0.5));
    return textureSampleLevel(image, sampling, (p - u.source.xy) / u.source.zw, 0.0);
}
fn progressiveGaussian(p: vec2f, crossAxis: bool) -> vec4f {
    let inner = u.filterData[3];
    var sum = scrollSample(p);
    var edge = 0u;
    if u.filterData[7].x > 0.0 {
        let outputBounds = select(u.filterData[5], u.filterData[4], crossAxis);
        if any(p < outputBounds.xy) || any(p >= outputBounds.zw) { return vec4f(0.0); }
        edge = u32(clamp(u.filterData[7].x - 1.0, 0.0, 3.0));
    }
    else if p.y < inner.y { edge = 1u; }
    else if p.y >= inner.w { edge = 3u; }
    else if p.x < inner.x { edge = 0u; }
    else if p.x >= inner.z { edge = 2u; }
    else { return sum; }
    let width = u.filterData[1][edge];
    if width <= 0.0 { return sum; }
    let distanceIn = (p[edge & 1u] - u.filterData[0][edge]) * select(1.0, -1.0, edge >= 2u);
    let d = clamp(1.0 - distanceIn / width, 0.0, 1.0);
    let sigma = u.filterData[2][edge] * d * d;
    if sigma <= 0.05 { return sum; }
    let axis = select(vec2f(1.0, 0.0), vec2f(0.0, 1.0), ((edge & 1u) == 1u) != crossAxis);
    let radius = ceil(3.0 * sigma);
    let stridePx = max(1.0, radius / 96.0);
    let k = -0.5 / (sigma * sigma);
    var weights = 1.0;
    for (var i = 0u; i < 48u; i++) {
        let a = f32(i * 2u + 1u) * stridePx;
        if a > radius { break; }
        let b = a + stridePx;
        let wa = exp(a * a * k);
        let wb = select(0.0, exp(b * b * k), b <= radius);
        let w = wa + wb;
        let off = axis * (a + stridePx * (wb / max(w, 1e-8)));
        sum += w * (scrollSample(p - off) + scrollSample(p + off));
        weights += 2.0 * w;
    }
    return sum / weights;
}

@fragment fn fs(@builtin(position) position: vec4f) -> @location(0) vec4f {
    let p = position.xy + u.destination.xy;
    if u.stops.z == -7.0 { return progressiveGaussian(p, false); }
    var coverage = clip_alpha_stops(p, u.clip, u.fade, u.stops.xy) * clamp(u.color.a, 0.0, 1.0);
    if u.params.y == 13.0 {
        let half = u.rect.zw * 0.5;
        coverage *= clamp(0.5 - sd_rounded(p - u.rect.xy - half, half, u.hole), 0.0, 1.0);
        // The first draw erases with the mask alone. Reading blurred alpha
        // here would count the original backdrop twice on translucent roots.
        if u.stops.z == -8.0 { return vec4f(coverage); }
        let raw = textureSampleLevel(image, sampling, (p - u.source.xy) / u.source.zw, 0.0);
        if u.stops.z == 1.0 { return filteredBackdrop(raw) * coverage; }
        return raw * coverage;
    }
    if u.params.w != 1.0 && u.hole.w > 0.0 {
        let d = length(p - u.hole.xy) - (u.hole.z + u.hole.w) * 0.5;
        coverage *= clamp(d / max(u.hole.w - u.hole.z, 1.0) + 0.5, 0.0, 1.0);
    }
    if u.stops.z == 4.0 { coverage *= maskAlpha(p); }
    if u.stops.z == 6.0 { return motionColor(p) * coverage; }
    if u.stops.z == 7.0 { return progressiveGaussian(p, true) * coverage; }
    var local = p;
    if u.inv0.w < 0.0 || coverage <= 0.0 { discard; }
    if u.inv0.w > 0.0 {
        let q = vec3f(p, 1.0);
        let w = dot(u.inv2.xyz, q);
        if !(w > 1e-6) { discard; }
        local = vec2f(dot(u.inv0.xyz, q), dot(u.inv1.xyz, q)) / w;
    } else if u.pose.y != 0.0 { local = rotate(p, -u.pose.y); }
    let uv = (local - u.source.xy) / u.source.zw;
    let size = vec2f(textureDimensions(image));
    let edge = clamp(min(uv, 1.0 - uv) * size + 0.5, vec2f(0.0), vec2f(1.0));
    if edge.x * edge.y <= 0.0 { discard; }
    var color = textureSampleLevel(image, sampling, uv, 0.0);
    if (u32(u.params.x) & 1u) != 0u { color = clamp(color, vec4f(0.0), vec4f(1.0)); }
    return color * (coverage * edge.x * edge.y);
}

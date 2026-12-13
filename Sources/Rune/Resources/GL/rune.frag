#ifdef GL_ES
precision highp sampler2D;
#endif

uniform vec2 uViewport;
uniform int uImageEncoded;
uniform sampler2D uGlyphAtlas;
uniform sampler2D uImageAtlas;

flat in vec4 rect;
flat in vec4 radii;
flat in vec4 fillColor;
flat in vec4 border;
flat in vec4 params;
flat in vec4 uv;
flat in vec4 clipRect;
flat in vec4 fade;
flat in vec4 originTurn;
out vec4 outColor;

float saturate(float x) { return clamp(x, 0.0, 1.0); }

vec4 premultiplied(vec4 color, float coverage) {
    float alpha = color.a * coverage;
    return vec4(color.rgb * alpha, alpha);
}

// Keep fractional mask coverage at shader precision, including on fixed-point GL texture filters.
float filteredGlyph(vec2 atlasUV) {
    ivec2 size = textureSize(uGlyphAtlas, 0);
    vec2 pixel = clamp(atlasUV, 0.0, 1.0) * vec2(size) - 0.5;
    ivec2 first = ivec2(floor(pixel));
    ivec2 last = clamp(first + ivec2(1), ivec2(0), size - 1);
    first = clamp(first, ivec2(0), size - 1);
    vec2 f = fract(pixel);
    float topLeft = texelFetch(uGlyphAtlas, first, 0).r;
    float topRight = texelFetch(uGlyphAtlas, ivec2(last.x, first.y), 0).r;
    float bottomLeft = texelFetch(uGlyphAtlas, ivec2(first.x, last.y), 0).r;
    float bottomRight = texelFetch(uGlyphAtlas, last, 0).r;
    return mix(mix(topLeft, topRight, f.x), mix(bottomLeft, bottomRight, f.x), f.y);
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

vec4 imageColor(vec4 c) {
    uint flags = uint(max(0.0, params.z) + 0.5);
    if ((flags & 57u) != 0u) {
        if (c.a <= 0.0) return vec4(0.0);
        vec3 linear = c.rgb;
        if (uImageEncoded != 0 && (flags & 16u) == 0u) {
            linear = mix(pow((linear + 0.055) / 1.055, vec3(2.4)), linear / 12.92, lessThanEqual(linear, vec3(0.04045)));
        } else if (uImageEncoded == 0 && (flags & 16u) != 0u) {
            // The reference atlas may contain mixed encodings. Undo the
            // texture's automatic sRGB decode on scene-linear bytes.
            linear = mix(1.055 * pow(linear, vec3(1.0 / 2.4)) - 0.055, 12.92 * linear, lessThanEqual(linear, vec3(0.0031308)));
        }
        if ((flags & 1u) != 0u) linear /= c.a;
        c.rgb = image_linear_srgb(linear, flags);
        if (uImageEncoded != 0) {
            vec3 x = clamp(c.rgb, 0.0, 1.0);
            c.rgb = mix(1.055 * pow(x, vec3(1.0 / 2.4)) - 0.055, 12.92 * x, lessThanEqual(x, vec3(0.0031308)));
        }
    }
    return premultiplied(c, 1.0);
}

int wrappedIndex(int x, int n, int wrap) {
    if (wrap == 2) return clamp(x, 0, n - 1);
    int period = wrap == 4 ? 2 * n : n;
    int m = x % period;
    if (m < 0) m += period;
    return m >= n ? period - 1 - m : m;
}

vec4 sampleImage(vec2 coords, vec2 point) {
    vec2 size = vec2(textureSize(uImageAtlas, 0));
    vec2 start = clamp(uv.xy, 0.0, 1.0) * size;
    vec2 end = clamp(uv.zw, 0.0, 1.0) * size;
    vec2 lower = min(start, end);
    vec2 upper = max(start, end);
    int wrap = int(max(params.w, 0.0) + 0.5);
    bool nearest = (uint(max(0.0, params.z) + 0.5) & 4u) != 0u;
    if (wrap <= 1 && all(greaterThan(border.zw, border.xy))) {
        lower = clamp(border.xy, vec2(0.0), size);
        upper = clamp(border.zw, vec2(0.0), size);
    }
    // Normalizing an integer texel edge can round it just outside its atlas slot.
    vec2 lo = min(floor(lower + lower * 1.1920929e-7), size - 1.0);
    vec2 hi = clamp(ceil(upper - upper * 1.1920929e-7) - 1.0, lo, size - 1.0);
    vec2 pixel;
    ivec2 first, last;
    if (wrap <= 1) {
        vec2 uvPos = mix(start, end, coords);
        if (nearest) return imageColor(texelFetch(uImageAtlas, ivec2(clamp(floor(uvPos), lo, hi)), 0));
        pixel = clamp(uvPos - 0.5, lo, hi);
        first = ivec2(floor(pixel));
        last = min(first + ivec2(1), ivec2(hi));
    } else {
        if (any(lessThanEqual(border.zw, vec2(0.0)))) return vec4(0.0);
        ivec2 dim = ivec2(hi - lo) + ivec2(1);
        vec2 uvPos = (point - border.xy) / border.zw * vec2(dim);
        if (wrap == 2) {
            uvPos = clamp(uvPos, vec2(-1.0), vec2(dim) + 1.0);
        } else {
            vec2 period = vec2(dim) * (wrap == 4 ? 2.0 : 1.0);
            uvPos = mix(uvPos, mod(uvPos, period), greaterThan(abs(uvPos), vec2(1048576.0)));
        }
        pixel = uvPos - (nearest ? 0.0 : 0.5);
        ivec2 b = ivec2(floor(pixel));
        first = ivec2(lo) + ivec2(wrappedIndex(b.x, dim.x, wrap), wrappedIndex(b.y, dim.y, wrap));
        if (nearest) return imageColor(texelFetch(uImageAtlas, first, 0));
        last = ivec2(lo) + ivec2(wrappedIndex(b.x + 1, dim.x, wrap), wrappedIndex(b.y + 1, dim.y, wrap));
    }
    vec2 f = fract(pixel);
    vec4 topLeft = imageColor(texelFetch(uImageAtlas, first, 0));
    vec4 topRight = imageColor(texelFetch(uImageAtlas, ivec2(last.x, first.y), 0));
    vec4 bottomLeft = imageColor(texelFetch(uImageAtlas, ivec2(first.x, last.y), 0));
    vec4 bottomRight = imageColor(texelFetch(uImageAtlas, last, 0));
    return mix(mix(topLeft, topRight, f.x), mix(bottomLeft, bottomRight, f.x), f.y);
}

float cornerRadius(vec2 p, vec4 corners) {
    if (p.x < 0.0) return p.y < 0.0 ? corners.x : corners.w;
    return p.y < 0.0 ? corners.y : corners.z;
}

// Negative radii select Rune's continuous-corner profile.
float boxDistance(vec2 p, vec2 halfSize, vec4 corners) {
    float raw = cornerRadius(p, corners);
    float r = min(abs(raw), max(0.0, min(halfSize.x, halfSize.y)));
    vec2 q = abs(p) - halfSize + r;
    float sd = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    if (raw >= 0.0 || r <= 0.0001) return sd;
    vec2 u = max(abs(p) - (halfSize - r * 1.528665), 0.0) / (r * 1.528665);
    if (min(u.x, u.y) <= 0.0) return sd;
    float squircle = (pow(pow(u.x, 2.4) + pow(u.y, 2.4), 1.0 / 2.4) - 1.0) * (r * 0.85);
    return mix(sd, squircle, 0.35 * saturate(min(u.x, u.y) * 2.0));
}

float sd_slanted(vec2 p, vec2 halfSize, vec4 corners, float tangent) {
    if (halfSize.y <= 0.0 || tangent == 0.0 || isnan(tangent) || isinf(tangent)) {
        return boxDistance(p, halfSize, corners);
    }
    float limit = halfSize.x / halfSize.y;
    float t = clamp(tangent, -limit, limit);
    float inv = inversesqrt(1.0 + t*t);
    float x = max(0.0, halfSize.x - abs(t)*halfSize.y);
    return boxDistance(vec2((p.x + t*p.y)*inv, p.y), vec2(x*inv, halfSize.y), corners);
}

float coverage(float sd) { return saturate(0.5 - sd); }

vec4 roundedRect(vec2 p, vec2 halfSize) {
    bool slanted = params.x >= 0.0 && uv.z == 0.0 && uv.w < 0.0;
    float outer = sd_slanted(p, halfSize, radii, slanted ? uv.x : 0.0);
    float outerCoverage = coverage(outer);
    if (border.a <= 0.0001 || outerCoverage <= 0.0) return premultiplied(fillColor, outerCoverage);
    float inner = outer - 10.0;
    if (params.x != 0.0) {
        // Per-edge widths are packed in top, right, bottom, left order.
        vec4 edges = params.x < 0.0 ? uv : vec4(params.x);
        vec2 shift = vec2(edges.w - edges.y, edges.x - edges.z) * 0.5;
        vec2 inset = vec2(edges.w + edges.y, edges.x + edges.z) * 0.5;
        vec4 insetRadius = (edges.xxzz + edges.wyyw) * 0.5;
        vec4 innerRadii = sign(radii) * max(abs(radii) - insetRadius, 0.0);
        inner = slanted ? outer + params.x : boxDistance(p - shift, max(halfSize - inset, 0.0), innerRadii);
    }
    float fillCoverage = border.a >= 0.999 ? coverage((outer + inner) * 0.5) : outerCoverage;
    vec4 stroke = premultiplied(border, max(outerCoverage - coverage(inner), 0.0));
    return stroke + premultiplied(fillColor, fillCoverage) * (1.0 - stroke.a);
}

float erfApprox(float x) {
    float t = 1.0 / (1.0 + 0.3275911 * abs(x));
    float factor = (((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t
        - 0.284496736) * t + 0.254829592) * t);
    return sign(x) * (1.0 - factor * exp(-x * x));
}

float gaussianShadow(vec2 p, vec2 halfSize, vec4 corners, float blur) {
    if (blur <= 0.5) return coverage(boxDistance(p, halfSize, corners));
    float sigma = max(blur * 0.5, 0.25);
    vec4 r4 = min(max(vec4(0.0), abs(corners)), vec4(min(halfSize.x, halfSize.y)));
    float low = max(-halfSize.y, p.y - 3.0 * sigma);
    float high = min(halfSize.y, p.y + 3.0 * sigma);
    if (low >= high) return 0.0;
    float strideY = (high - low) * 0.25;
    float inv = 1.0 / (1.41421356 * sigma);
    float sum = 0.0;
    for (int i = 0; i < 4; ++i) {
        float y = low + (float(i) + 0.5) * strideY;
        vec2 c2 = (y > 0.0 ? r4.wz : r4.xy);
        vec2 dyCorner = max(vec2(0.0), vec2(abs(y)) - (vec2(halfSize.y) - c2));
        vec2 halfWidth = vec2(halfSize.x) - c2 + sqrt(max(vec2(0.0), c2 * c2 - dyCorner * dyCorner));
        float integralX = 0.5 * (erfApprox((p.x + halfWidth.x) * inv) - erfApprox((p.x - halfWidth.y) * inv));
        float dy = (y - p.y) / sigma;
        sum += integralX * (0.3989422804 / sigma) * exp(-0.5 * dy * dy) * strideY;
    }
    return saturate(sum);
}

float dropShadow(vec2 pixel) {
    vec4 caster = border.z > 0.0 && border.w > 0.0 ? border : rect;
    vec2 halfSize = caster.zw * 0.5;
    vec2 casterPoint = pixel - caster.xy - halfSize;
    vec2 p = casterPoint - uv.xy;
    vec4 r4 = max(vec4(0.0), abs(radii) + vec4(params.z));
    float shadow = gaussianShadow(p, max(halfSize + params.z, 0.0), r4, params.x);
    if (params.w > 0.5) shadow *= 1.0 - coverage(boxDistance(casterPoint, halfSize, radii));
    return shadow;
}

float ringCoverage(vec2 p, vec2 halfSize, float width, float outerCoverage) {
    float inner = boxDistance(p, max(halfSize - width, 0.0), max(abs(radii) - width, 0.0));
    return max(outerCoverage - coverage(inner), 0.0);
}

vec4 linearGradient(vec2 p, vec2 halfSize, float outerCoverage) {
    vec2 dir = vec2(cos(params.z), sin(params.z));
    float extent = dot(abs(dir), halfSize);
    float t = extent > 0.0001 ? saturate(0.5 + dot(p, dir) / (2.0 * extent)) : 0.5;
    float mask = params.x > 0.0 ? ringCoverage(p, halfSize, params.x, outerCoverage) : outerCoverage;
    return premultiplied(mix(fillColor, border, t), mask);
}

float segment(vec2 pixel) {
    vec2 edge = uv.zw - uv.xy;
    float len2 = dot(edge, edge);
    float halfWidth = max(params.x, 1.0) * 0.5;
    float weight = saturate(params.x);
    if (len2 < 0.000001) return coverage(length(pixel - uv.xy) - halfWidth) * weight;
    if (params.z >= 0.5) {
        float t = saturate(dot(pixel - uv.xy, edge) / len2);
        return coverage(length(pixel - (uv.xy + edge * t)) - halfWidth) * weight;
    }
    float len = sqrt(len2);
    vec2 dir = edge / len;
    vec2 p = pixel - (uv.xy + uv.zw) * 0.5;
    vec2 q = abs(vec2(dot(p, dir), dot(p, vec2(-dir.y, dir.x)))) - vec2(len * 0.5, halfWidth);
    return coverage(length(max(q, 0.0)) + min(max(q.x, q.y), 0.0)) * weight;
}

float cross2(vec2 a, vec2 b) { return a.x * b.y - a.y * b.x; }

float triangle(vec2 pixel) {
    vec2 vertices[3] = vec2[3](uv.xy, uv.zw, originTurn.xy);
    float area = cross2(vertices[1] - vertices[0], vertices[2] - vertices[0]);
    if (abs(area) < 0.00001) return 0.0;
    int aaMask = int(round(params.x));
    float result = 1.0;
    for (int i = 0; i < 3; ++i) {
        vec2 edge = vertices[(i + 1) % 3] - vertices[i];
        float len = length(edge);
        if (len < 0.00001) return 0.0;
        vec2 oriented = edge * sign(area);
        float d = cross2(pixel - vertices[i], oriented) / len;
        if ((aaMask & (1 << i)) != 0) {
            result = min(result, coverage(d));
        } else {
            // Half-open interior edges let adjacent triangles own their shared edge exactly once.
            bool ownsTie = oriented.y > 0.0 || (oriented.y == 0.0 && oriented.x < 0.0);
            if (d > 0.0 || (d == 0.0 && !ownsTie)) return 0.0;
        }
    }
    return result;
}

float ringArc(vec2 p, vec2 halfSize, float radius) {
    const float quarterTurn = 1.5707963268;
    float r = clamp(radius, 0.0, min(halfSize.x, halfSize.y));
    vec2 straight = halfSize - r;
    float top = 2.0 * straight.x;
    float side = 2.0 * straight.y;
    float arc = quarterTurn * r;
    if (p.y <= -straight.y && abs(p.x) <= straight.x) return p.x + straight.x;
    if (p.x > straight.x && p.y < -straight.y) return top + atan(p.x - straight.x, -p.y - straight.y) * r;
    if (p.x >= straight.x && abs(p.y) <= straight.y) return top + arc + (p.y + straight.y);
    if (p.x > straight.x && p.y > straight.y) return top + arc + side + atan(p.y - straight.y, p.x - straight.x) * r;
    if (p.y >= straight.y && abs(p.x) <= straight.x) return top + 2.0 * arc + side + (straight.x - p.x);
    if (p.x < -straight.x && p.y > straight.y) return 2.0 * top + 2.0 * arc + side + atan(-p.x - straight.x, p.y - straight.y) * r;
    if (p.x <= -straight.x && abs(p.y) <= straight.y) return 2.0 * top + 3.0 * arc + side + (straight.y - p.y);
    float angle = clamp(atan(-p.y - straight.y, -p.x - straight.x), 0.0, quarterTurn);
    return 2.0 * top + 3.0 * arc + 2.0 * side + angle * r;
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

float dashedRing(vec2 p, vec2 halfSize, float outerCoverage) {
    float width = max(0.5, params.x);
    float mask = ringCoverage(p, halfSize, width, outerCoverage);
    if (mask <= 0.0) return 0.0;
    float radius = max(0.0, abs(cornerRadius(p, radii)) - width * 0.5);
    float arc = ringArc(p, max(halfSize - width * 0.5, 0.0), radius);
    float period = max(params.z + params.w, 1.0);
    float pos = mod(arc + uv.x, period);
    float dash = max(min(saturate(pos + 0.5), saturate(params.z - pos + 0.5)), saturate(pos - period + params.z + 0.5));
    return mask * dash;
}

vec4 shade(vec2 pixel) {
    vec2 halfSize = rect.zw * 0.5;
    vec2 p = pixel - (rect.xy + halfSize);
    if (originTurn.z != 0.0) {
        float c = cos(-originTurn.z);
        float s = sin(-originTurn.z);
        p = mat2(c, s, -s, c) * p;
    }

    // Layer, backdrop and effect markers are handled by the pass encoder.
    int kind = int(round(params.y));
    if (kind == 0) return roundedRect(p, halfSize);
    if (kind == 1) return premultiplied(fillColor, dropShadow(pixel));
    if (kind == 2) {
        float mask;
        if (params.z == 1.0 && originTurn.z == 0.0) {
            vec2 offset = pixel - rect.xy;
            if (any(lessThan(offset, vec2(0.0))) || any(greaterThanEqual(offset, rect.zw))) return vec4(0.0);
            vec2 size = vec2(textureSize(uGlyphAtlas, 0));
            vec2 start = uv.xy * size;
            vec2 texel = floor(start + abs(start) * 1.1920929e-7) + floor(offset);
            if (any(lessThan(texel, vec2(0.0))) || any(greaterThanEqual(texel, size))) return vec4(0.0);
            mask = texelFetch(uGlyphAtlas, ivec2(texel), 0).r;
        } else {
            vec2 coords = (p + halfSize) / max(rect.zw, 0.0001);
            if (any(lessThan(coords, vec2(0.0))) || any(greaterThan(coords, vec2(1.0)))) return vec4(0.0);
            mask = filteredGlyph(uv.xy + (uv.zw - uv.xy) * coords);
        }
        if (params.w > 0.0 && abs(params.w - 1.0) > 0.001) mask = pow(saturate(mask), params.w);
        return premultiplied(fillColor, mask);
    }
    if (kind == 5) return premultiplied(fillColor, segment(pixel));
    if (kind == 6) return premultiplied(fillColor, triangle(pixel));

    if (kind == 10 && uv.w > 0.5) {
        return premultiplied(fillColor, deco_line_cov(p + halfSize, rect.zw, params.x, uv));
    }
    float tangent = (kind == 4 || (kind == 11 && uv.z == 0.0)) ? uv.w : 0.0;
    float outerCoverage = coverage(sd_slanted(p, halfSize, radii, tangent));
    if (outerCoverage <= 0.0) return vec4(0.0);
    if (kind == 3) {
        vec4 r4 = max(vec4(0.0), abs(radii) - vec4(params.z));
        float lit = gaussianShadow(p - uv.xy, max(halfSize - params.z, 0.0), r4, params.x);
        return premultiplied(fillColor, outerCoverage * saturate(1.0 - lit));
    }
    if (kind == 4) return linearGradient(p, halfSize, outerCoverage);
    if (kind == 7) {
        vec2 coords = clamp((p + halfSize) / max(rect.zw, 0.0001), 0.0, 1.0);
        vec4 tex = sampleImage(coords, p + halfSize + rect.xy);
        uint flags = uint(max(0.0, params.z) + 0.5);
        if ((flags & 2u) != 0u) tex = vec4(tex.a);
        else if ((flags & 64u) != 0u) {
            if (uImageEncoded != 0) {
                tex.rgb = max(vec3(tex.a) - tex.rgb, vec3(0.0));
            } else if (tex.a > 0.0) {
                vec3 x = clamp(tex.rgb / tex.a, 0.0, 1.0);
                vec3 inv = 1.0 - mix(1.055 * pow(x, vec3(1.0 / 2.4)) - 0.055, 12.92 * x, lessThanEqual(x, vec3(0.0031308)));
                tex.rgb = mix(pow((inv + 0.055) / 1.055, vec3(2.4)), inv / 12.92, lessThanEqual(inv, vec3(0.04045))) * tex.a;
            }
        }
        return tex * vec4(fillColor.rgb, 1.0) * (fillColor.a * outerCoverage);
    }
    if (kind == 10) return premultiplied(fillColor, dashedRing(p, halfSize, outerCoverage));
    if (kind == 11 && params.z < 0.0) {
        vec2 local = p + halfSize - uv.xy;
        float t;
        if (uv.z > 0.0) {
            t = length(local / max(uv.zw, vec2(1e-6)));
        } else if (uv.z < 0.0) {
            float horizontal = local.x < 0.0 ? -1.57079633 : 1.57079633;
            float angle = local.y == 0.0 ? (local.x == 0.0 ? 0.0 : horizontal) : atan(local.x, -local.y);
            float turn = (angle - uv.w) * 0.159154943;
            t = turn - floor(turn);
        } else {
            t = 0.5 + dot(p, uv.xy);
        }
        bool clipStart = params.x >= 1.5, clipEnd = params.w >= 1.5;
        float lo = clipStart ? params.x - 2.0 : params.x;
        float hi = clipEnd ? params.w - 2.0 : params.w;
        if ((clipStart && t < lo) || (clipEnd && t >= hi)) return vec4(0.0);
        float u = hi <= lo + 1e-6 ? (t >= lo ? 1.0 : 0.0) : clamp((t - lo) / (hi - lo), 0.0, 1.0);
        return mix(fillColor, border, u) * outerCoverage;
    }
    if (kind == 11) {
        float t = uv.z == 0.0 ? saturate(0.5 + dot(p, uv.xy)) : saturate(length((pixel - uv.xy) / max(uv.zw, 0.001)));
        return premultiplied(mix(fillColor, border, t), outerCoverage);
    }
    return vec4(0.0);
}

void main() {
    // GL framebuffer coordinates start at the bottom. All atlas UVs and Rune geometry start at the top.
    vec2 pixel = vec2(gl_FragCoord.x, uViewport.y - gl_FragCoord.y);
    vec2 clipped = clamp(min(pixel - clipRect.xy, clipRect.xy + clipRect.zw - pixel) + 0.5, 0.0, 1.0);
    float mask = clipped.x * clipped.y;
    if (clipRect.z <= 0.0 || clipRect.w <= 0.0 || mask <= 0.0) {
        outColor = vec4(0.0);
        return;
    }
    if (fade.z != 0.0) mask *= mix(fade.w, 1.0, saturate(dot(pixel - originTurn.xy, fade.xy) * fade.z));
    outColor = shade(pixel) * mask;
}

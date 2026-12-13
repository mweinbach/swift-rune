#ifdef GL_ES
precision highp sampler2D;
#endif

uniform sampler2D uSource;
uniform sampler2D uBlurred;
uniform int uMode;
uniform int uRadius;
uniform int uHorizontal;
uniform int uSRGBBlend;
uniform int uDisplaySRGB;
uniform vec4 uBounds; // Inclusive texture coordinates for the blur kernel.
uniform vec4 uRect;
uniform vec4 uClip;
uniform vec4 uRadii;
uniform vec4 uFade;
uniform vec4 uPose;   // Fade origin, rotation (radians), group opacity.
// The production RenderFrame ABI supplies four independently faded clip edges
// in screen coordinates and rotates around an explicit pivot.
uniform int uFrameStyle;
// The w component of row 0 selects no transform, a matrix, or singular.
uniform vec4 uInverseRows[3];
uniform int uFilterTag;
uniform int uFilterSRGB;
uniform vec4 uFilter[10];
uniform vec4 uFrameClip;
uniform vec4 uClipWidths;
uniform vec4 uClipOffsets;
uniform vec4 uClipCorners;
uniform vec2 uFadeStops;
uniform vec4 uHole;
// Device-pixel rectangles in the scene's top-left coordinate space. Zero
// dimensions select the full texture for simple full-viewport WebGL callers.
uniform vec4 uTargetRect;
uniform vec4 uSourceRect;
uniform vec4 uClearColor;
out vec4 outColor;

#ifndef RUNE_ROOT_PASS
float frameBoxDistance(vec2 p, vec2 halfSize, vec4 corners) {
    float r = p.x > 0.0 ? (p.y > 0.0 ? corners.z : corners.y) : (p.y > 0.0 ? corners.w : corners.x);
    vec2 edge = halfSize - abs(p);
    if (r < 0.0) {
        float e = 1.52866483 * min(-r, min(halfSize.x, halfSize.y));
        vec2 v = vec2(e) - edge;
        if (min(v.x, v.y) <= 0.0) return max(-edge.x, -edge.y);
        float t = atan(v.y, v.x) * (4.0 / 3.14159265) - 1.0;
        float t2 = t * t;
        return length(v) - e * (1.14602295 + t2 * (-0.37573161 + t2 * (0.30796609 - 0.07724354 * t2)));
    }
    r = min(r, min(halfSize.x, halfSize.y));
    vec2 q = vec2(r) - edge;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

float edgeRamp(float d, float width) {
    if (width == 0.0) return clamp(d + 0.5, 0.0, 1.0);
    float x = clamp(d / abs(width), 0.0, 1.0);
    return width < 0.0 ? x : x * x * (3.0 - 2.0 * x);
}

float edgeRampStops(float d, float width, vec4 ts, vec4 ys) {
    if (width == 0.0) return clamp(d + 0.5, 0.0, 1.0);
    float w = abs(width);
    if (d >= w) return 1.0;
    if (d <= 0.0) return 0.0;
    float x = d / w;
    float px = 0.0, py = 0.0;
    for (int k = 0; k < 4; ++k) {
        float nx = ts[k], ny = ys[k];
        if (x <= nx) {
            float span = nx - px;
            return span > 1e-6 ? mix(py, ny, (x - px) / span) : ny;
        }
        px = nx;
        py = ny;
    }
    return 1.0;
}

float frameCoverage(vec2 p) {
    if (!(uFrameClip.z > uFrameClip.x && uFrameClip.w > uFrameClip.y)) return 0.0;
    vec4 distances = vec4(p - uFrameClip.xy, uFrameClip.zw - p);
    bool anyStops = any(greaterThanEqual(uClipOffsets, vec4(2.0)));
    vec4 ts = vec4(1.0);
    vec4 ys = vec4(1.0);
    if (anyStops) {
        uint lo = uint(uFadeStops.x + 0.5);
        uint hi = uint(uFadeStops.y + 0.5);
        ts = vec4(float(lo & 0xFFu), float((lo >> 16u) & 0xFFu), float((hi >> 8u) & 0xFFu), 200.0) * (1.0 / 200.0);
        ys = vec4(float((lo >> 8u) & 0xFFu), float(hi & 0xFFu), float((hi >> 16u) & 0xFFu), 200.0) * (1.0 / 200.0);
    }
    float alpha = 1.0;
    for (int i = 0; i < 4; i++) {
        float d = distances[i], width = uClipWidths[i], rawOff = uClipOffsets[i];
        bool isStops = rawOff >= 2.0;
        float offset = isStops ? (rawOff - 2.0) : rawOff;
        float a;
        if (offset >= 1.0) {
            a = edgeRamp(d, 0.0);
        } else if (offset > 0.0) {
            float shifted = d + offset * abs(width);
            float r = isStops ? edgeRampStops(shifted, width, ts, ys) : edgeRamp(shifted, width);
            a = min(edgeRamp(d, 0.0), r);
        } else if (isStops) {
            a = edgeRampStops(d, width, ts, ys);
        } else {
            a = edgeRamp(d, width);
        }
        alpha *= a;
    }
    if (any(notEqual(uClipCorners, vec4(0.0)))) {
        vec2 halfSize = (uFrameClip.zw - uFrameClip.xy) * 0.5;
        alpha *= clamp(0.5 - frameBoxDistance(p - uFrameClip.xy - halfSize, halfSize, uClipCorners), 0.0, 1.0);
    }
    return alpha;
}

float clipCoverage(vec2 point) {
    if (any(lessThanEqual(uClip.zw, vec2(0.0)))) return 0.0;
    vec2 coverage = clamp(min(point - uClip.xy, uClip.xy + uClip.zw - point) + 0.5, 0.0, 1.0);
    return coverage.x * coverage.y;
}

// Rune's negative radii select a continuous corner; positive radii select a circle.
float boxDistance(vec2 p, vec2 halfSize) {
    float radius = p.x < 0.0 ? (p.y < 0.0 ? uRadii.x : uRadii.w)
                             : (p.y < 0.0 ? uRadii.y : uRadii.z);
    float r = min(abs(radius), max(0.0, min(halfSize.x, halfSize.y)));
    vec2 q = abs(p) - halfSize + r;
    float circular = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    if (radius >= 0.0 || r <= 1e-4) return circular;
    vec2 u = max(abs(p) - (halfSize - r * 1.528665), 0.0) / (r * 1.528665);
    if (min(u.x, u.y) <= 0.0) return circular;
    float continuous = (pow(pow(u.x, 2.4) + pow(u.y, 2.4), 1.0 / 2.4) - 1.0) * (r * 0.85);
    return mix(circular, continuous, 0.35 * clamp(min(u.x, u.y) * 2.0, 0.0, 1.0));
}

vec4 blur(ivec2 px) {
    ivec2 low = ivec2(uBounds.xy), high = ivec2(uBounds.zw);
    if (any(lessThan(px, low)) || any(greaterThan(px, high))) return texelFetch(uSource, px, 0);
    ivec2 direction = uHorizontal != 0 ? ivec2(1, 0) : ivec2(0, 1);
    vec4 sum = vec4(0.0);
    for (int i = -uRadius; i <= uRadius; ++i) {
        sum += texelFetch(uSource, clamp(px + i * direction, low, high), 0);
    }
    return sum / float(uRadius * 2 + 1);
}

vec4 layerTexel(ivec2 texel, ivec2 dims, bool clampUnit) {
    if (any(lessThan(texel, ivec2(0))) || any(greaterThanEqual(texel, dims))) return vec4(0.0);
    vec4 c = texelFetch(uSource, ivec2(texel.x, dims.y - 1 - texel.y), 0);
    return clampUnit ? clamp(c, 0.0, 1.0) : c;
}

vec2 maskStop(int i) {
    vec4 pair = uFilter[2 + i / 2];
    return (i & 1) == 0 ? pair.xy : pair.zw;
}

float maskAlpha(vec2 pos) {
    int count = int(clamp(uFilter[1].x, 0.0, 16.0));
    if (count == 0) return 1.0;
    float t = 0.5 + dot(pos - uFilter[0].xy, uFilter[0].zw);
    vec2 prev = maskStop(0);
    if (t < prev.x) return prev.y;
    for (int i = 1; i < 16; ++i) {
        if (i >= count) break;
        vec2 next = maskStop(i);
        if (t < next.x) {
            float span = next.x - prev.x;
            float f = span > 1e-6 ? clamp((t - prev.x) / span, 0.0, 1.0) : 0.0;
            return mix(prev.y, next.y, f);
        }
        prev = next;
    }
    return prev.y;
}

vec4 filteredBackdrop(vec4 color) {
    vec4 straight = vec4(0.0);
    if (color.a > 1e-6) {
        straight = vec4(color.rgb / color.a, clamp(color.a, 0.0, 1.0));
        if (uFilterSRGB == 0) {
            vec3 v = abs(straight.rgb);
            vec3 encoded = 1.055 * pow(max(v, vec3(1e-6)), vec3(1.0 / 2.4)) - 0.055;
            straight.rgb = sign(straight.rgb) * mix(encoded, 12.92 * v, lessThanEqual(v, vec3(0.0031308)));
        }
    }
    vec4 c = clamp(vec4(dot(uFilter[0], straight), dot(uFilter[1], straight),
                        dot(uFilter[2], straight), dot(uFilter[3], straight)) + uFilter[4], 0.0, 1.0);
    if (uFilterSRGB == 0) {
        vec3 decoded = pow((c.rgb + 0.055) / 1.055, vec3(2.4));
        c.rgb = mix(decoded, c.rgb / 12.92, lessThanEqual(c.rgb, vec3(0.04045)));
    }
    return vec4(c.rgb * c.a, c.a);
}

// Bilinear taps falling outside the captured layer contribute transparent
// black, including in the half-pixel fringe along a translated edge.
vec4 shutterSample(vec2 p, ivec2 dims, bool additive) {
    vec2 at = p - 0.5;
    ivec2 q = ivec2(floor(at));
    vec2 f = fract(at);
    return mix(mix(layerTexel(q, dims, additive), layerTexel(q + ivec2(1, 0), dims, additive), f.x),
               mix(layerTexel(q + ivec2(0, 1), dims, additive), layerTexel(q + ivec2(1, 1), dims, additive), f.x), f.y);
}

vec4 motionColor(vec2 pos, vec2 pixel, ivec2 dims, bool additive) {
    vec2 d = pos - uFilter[0].xy;
    vec2 v = uFilter[0].zw + vec2(dot(d, uFilter[1].xy), dot(d, uFilter[1].zw));
    float len = length(v);
    float radius = uFilter[2].z;
    if (len > radius) { v *= radius / len; len = radius; }
    if (len < 0.25) return shutterSample(pixel, dims, additive);
    int count = clamp(int(ceil(len)), 3, 64);
    vec4 sum = vec4(0.0);
    float weights = 0.0;
    for (int i = 0; i < 64; ++i) {
        if (i >= count) break;
        float t = (float(i) + 0.5) / float(count) - 0.5;
        float w = uFilter[2].w > 0.5 ? 0.5 * (1.0 + cos(6.28318530718 * t)) : 1.0;
        sum += shutterSample(pixel - v * t, dims, additive) * w;
        weights += w;
    }
    return sum / max(weights, 1e-4);
}

vec4 scrollSample(vec2 pos, vec2 dims) {
    vec4 bounds = uFilter[0];
    if (uFilter[7].x > 0.0) {
        vec4 crop = uMode == 8 ? uFilter[6] : uFilter[5];
        bounds = vec4(max(bounds.xy, crop.xy), min(bounds.zw, crop.zw));
    }
    vec2 p = clamp(pos, bounds.xy + 0.5, max(bounds.xy + 0.5, bounds.zw - 0.5));
    vec2 coord = (p - uSourceRect.xy) / dims;
    return textureLod(uSource, vec2(coord.x, 1.0 - coord.y), 0.0);
}

vec4 progressiveGaussian(vec2 p, vec2 dims, bool crossAxis) {
    vec4 inner = uFilter[3];
    int edge = p.y < inner.y ? 1 : p.y >= inner.w ? 3 : p.x < inner.x ? 0 : p.x >= inner.z ? 2 : -1;
    if (uFilter[7].x > 0.0) {
        vec4 outputBounds = crossAxis ? uFilter[4] : uFilter[5];
        if (any(lessThan(p, outputBounds.xy)) || any(greaterThanEqual(p, outputBounds.zw))) return vec4(0.0);
        edge = clamp(int(uFilter[7].x) - 1, 0, 3);
    }
    vec4 sum = scrollSample(p, dims);
    if (edge < 0 || uFilter[1][edge] <= 0.0) return sum;
    float distanceIn = (p[edge & 1] - uFilter[0][edge]) * (edge < 2 ? 1.0 : -1.0);
    float d = clamp(1.0 - distanceIn / uFilter[1][edge], 0.0, 1.0);
    float sigma = uFilter[2][edge] * d * d;
    if (sigma <= 0.05) return sum;
    vec2 axis = (((edge & 1) == 1) != crossAxis) ? vec2(0.0, 1.0) : vec2(1.0, 0.0);
    float radius = ceil(3.0 * sigma);
    float stridePx = max(1.0, radius / 96.0);
    float k = -0.5 / (sigma * sigma);
    float weights = 1.0;
    for (int i = 0; i < 48; ++i) {
        float a = float(i * 2 + 1) * stridePx;
        if (a > radius) break;
        float b = a + stridePx;
        float wa = exp(a * a * k);
        float wb = b <= radius ? exp(b * b * k) : 0.0;
        float w = wa + wb;
        vec2 off = axis * (a + stridePx * (wb / max(w, 1e-8)));
        sum += w * (scrollSample(p - off, dims) + scrollSample(p + off, dims));
        weights += 2.0 * w;
    }
    return sum / weights;
}

// Positive-sigma shadows sample the reduced alpha of the *painted* layer.
// Its logical extent can be smaller than the reusable source texture.
uniform sampler2D uShadow0;
uniform sampler2D uShadow1;
uniform sampler2D uShadow2;
uniform sampler2D uShadow3;
uniform vec4 uShadowKernel[16];
uniform vec4 uShadowMap[4];
uniform vec4 uShadowGeo[16];
uniform vec4 uShadowColor[16];
uniform vec4 uShadowMeta; // logical span, entry count, accumulation flag

vec4 zeroBorder(sampler2D tex, vec2 q, vec2 used) {
    vec2 edge = clamp(min(q, used - q) + 0.5, 0.0, 1.0);
    if (edge.x <= 0.0 || edge.y <= 0.0) return vec4(0.0);
    vec2 at = clamp(q, vec2(0.5), max(vec2(0.5), used - 0.5));
    vec2 uv = at / vec2(textureSize(tex, 0));
    return textureLod(tex, vec2(uv.x, 1.0 - uv.y), 0.0) * edge.x * edge.y;
}

float shadowSharpAlpha(vec2 p, vec2 used, bool additive) {
    if (!additive) return zeroBorder(uSource, p, used).a;
    vec2 q = p - 0.5;
    vec2 b = floor(q);
    vec2 f = fract(q);
    vec4 weights = vec4(1.0 - f.x, f.x, 1.0 - f.x, f.x) *
                   vec4(1.0 - f.y, 1.0 - f.y, f.y, f.y);
    float result = 0.0;
    ivec2 dims = textureSize(uSource, 0);
    for (int i = 0; i < 4; ++i) {
        vec2 at = b + vec2(float(i & 1), float(i / 2));
        if (all(greaterThanEqual(at, vec2(0.0))) && all(lessThan(at, used))) {
            result += weights[i] * layerTexel(ivec2(at), dims, true).a;
        }
    }
    return result;
}

float shadowTap(vec2 q, bool sharp, bool additive) {
    if (sharp) return shadowSharpAlpha(q, uFilter[2].zw, additive);
    return zeroBorder(uSource, q, uFilter[0].xy).r;
}

float shadowBlur(vec2 pos) {
    int mode = int(uFilter[0].z + 0.5);
    bool additive = uFilter[1].w > 0.5;
    float pad = uFilter[1].z;
    vec2 origin = uFilter[2].xy - pad;
    if (mode == 2) {
        // Average true pixel overlap before reduction. Padding contributes
        // transparent black even when the visible subrect touches an edge.
        vec2 stepPx = uFilter[1].xy;
        vec2 lo = (pos - 0.5) * stepPx + origin;
        vec2 hi = (pos + 0.5) * stepPx + origin;
        ivec2 low = max(ivec2(0), ivec2(floor(lo)));
        ivec2 high = min(ivec2(uFilter[2].zw), ivec2(ceil(hi)));
        float sum = 0.0;
        ivec2 dims = textureSize(uSource, 0);
        for (int y = low.y; y < high.y; ++y) {
            float wy = min(hi.y, float(y + 1)) - max(lo.y, float(y));
            for (int x = low.x; x < high.x; ++x) {
                float wx = min(hi.x, float(x + 1)) - max(lo.x, float(x));
                sum += wx * wy * layerTexel(ivec2(x, y), dims, additive).a;
            }
        }
        return sum / (stepPx.x * stepPx.y);
    }
    bool sharp = mode == 3;
    vec2 q = sharp ? pos + origin : pos;
    vec2 axis = mode == 1 ? vec2(0.0, 1.0) : vec2(1.0, 0.0);
    float sum = shadowTap(q, sharp, additive) * uShadowKernel[0].y;
    int count = int(uFilter[0].w + 0.5);
    for (int i = 1; i < 16; ++i) {
        if (i >= count) break;
        vec2 delta = axis * uShadowKernel[i].x;
        sum += uShadowKernel[i].y *
            (shadowTap(q + delta, sharp, additive) + shadowTap(q - delta, sharp, additive));
    }
    return sum;
}

float shadowMask(int slot, vec2 p) {
    vec4 map = uShadowMap[slot];
    vec2 q = (p + map.xx) * map.yz;
    if (slot == 0) return zeroBorder(uShadow0, q, vec2(textureSize(uShadow0, 0))).r;
    if (slot == 1) return zeroBorder(uShadow1, q, vec2(textureSize(uShadow1, 0))).r;
    if (slot == 2) return zeroBorder(uShadow2, q, vec2(textureSize(uShadow2, 0))).r;
    return zeroBorder(uShadow3, q, vec2(textureSize(uShadow3, 0))).r;
}

vec4 evaluateShadows(vec2 point) {
    if (uShadowMeta.w > 0.5)
        return zeroBorder(uBlurred, point - uFilter[0].xy, uFilter[0].zw);
    vec4 stack = vec4(0.0);
    for (int i = 0; i < 16; ++i) {
        if (float(i) >= uShadowMeta.z) break;
        vec4 geo = uShadowGeo[i];
        vec2 p = point - uSourceRect.xy - geo.xy;
        float a = geo.z < -0.5 ? shadowSharpAlpha(p, uShadowMeta.xy, uFrameStyle == 2)
                               : shadowMask(clamp(int(geo.z + 0.5), 0, 3), p - uFilter[1].xy);
        vec4 layerColor = uShadowColor[i] * a;
        stack = layerColor + stack * (1.0 - layerColor.a);
    }
    return stack;
}

vec4 layer(ivec2 px, vec2 frag, vec2 size) {
    vec2 halfSize = uRect.zw * 0.5, center = uRect.xy + halfSize;
    vec2 pivot = uFrameStyle == 0 ? center : uPose.xy;
    vec2 rel = frag - pivot;
    float s = sin(-uPose.z), c = cos(-uPose.z);
    vec2 local = vec2(c * rel.x - s * rel.y, s * rel.x + c * rel.y);
    bool transformed = uInverseRows[0].w > 0.0;
    vec2 position = uPose.z == 0.0 ? frag : pivot + local;
    if (uInverseRows[0].w < 0.0) discard;
    if (transformed) {
        vec3 q = vec3(frag, 1.0);
        float w = dot(uInverseRows[2].xyz, q);
        if (!(w > 1e-6)) discard;
        position = vec2(dot(uInverseRows[0].xyz, q), dot(uInverseRows[1].xyz, q)) / w;
        local = position - center;
    }
    float coverage;
    if (uFrameStyle != 0) {
        coverage = frameCoverage(frag);
        if (uHole.w > 0.0) {
            float d = length(frag - uHole.xy) - (uHole.z + uHole.w) * 0.5;
            coverage *= clamp(d / max(uHole.w - uHole.z, 1.0) + 0.5, 0.0, 1.0);
        }
    } else {
        coverage = clipCoverage(frag);
        if (any(greaterThan(uRadii, vec4(0.0)))) {
            coverage *= clamp(0.5 - boxDistance(local, halfSize), 0.0, 1.0);
        }
        if (uFade.z != 0.0) {
            float progress = clamp(dot(frag - uPose.xy, uFade.xy) * uFade.z, 0.0, 1.0);
            coverage *= mix(uFade.w, 1.0, progress);
        }
    }
    if (uFilterTag == 4) coverage *= maskAlpha(frag);
    if (coverage <= 0.0 && uMode == 1) discard;
    vec4 source = uSourceRect.z > 0.0 ? uSourceRect : vec4(0.0, 0.0, size);
    vec2 sourcePixel = ((position - source.xy) / source.zw) * size;
    bool additive = (uFrameStyle == 2);
    ivec2 dims = ivec2(size);
    vec4 value;
    if (uFilterTag == 8) {
        vec4 shadow = evaluateShadows(position);
        vec4 sharp = vec4(0.0);
        if (all(greaterThanEqual(sourcePixel, vec2(0.0))) && all(lessThan(sourcePixel, uShadowMeta.xy)))
            sharp = layerTexel(ivec2(floor(sourcePixel)), dims, additive);
        return (sharp + shadow * (1.0 - sharp.a)) * (clamp(uPose.w, 0.0, 1.0) * coverage);
    }
    if (uFilterTag == 6)
        return motionColor(frag, sourcePixel, dims, additive) * (clamp(uPose.w, 0.0, 1.0) * coverage);
    if (uFilterTag == 7)
        return progressiveGaussian(frag, size, true) * (clamp(uPose.w, 0.0, 1.0) * coverage);
    if (uMode == 1 && (any(lessThanEqual(sourcePixel, vec2(-0.5))) ||
        any(greaterThanEqual(sourcePixel, size + vec2(0.5))))) discard;
    if (!transformed && uPose.z == 0.0 && all(equal(source.zw, size))) {
        ivec2 texel = ivec2(floor(sourcePixel));
        if (any(lessThan(texel, ivec2(0))) || any(greaterThanEqual(texel, dims))) return vec4(0.0);
        value = layerTexel(texel, dims, additive);
    } else if (additive) {
        // Clamp each PlusLighter texel to [0, 1] before bilinear interpolation (#1228).
        vec2 samplePos = sourcePixel - vec2(0.5);
        vec2 base = floor(samplePos);
        vec2 f = samplePos - base;
        ivec2 t0 = ivec2(base);
        value = mix(
            mix(layerTexel(t0, dims, true), layerTexel(t0 + ivec2(1, 0), dims, true), f.x),
            mix(layerTexel(t0 + ivec2(0, 1), dims, true), layerTexel(t0 + ivec2(1, 1), dims, true), f.x),
            f.y
        );
    } else {
        // Match the oracle's transparent bilinear border on GLES (which lacks CLAMP_TO_BORDER).
        vec2 edge = clamp(min(sourcePixel, size - sourcePixel) + 0.5, 0.0, 1.0);
        value = texture(uSource, vec2(sourcePixel.x, size.y - sourcePixel.y) / size) * (edge.x * edge.y);
    }
    return value * (clamp(uPose.w, 0.0, 1.0) * coverage);
}

#endif

vec3 encodeSRGB(vec3 x) {
    return mix(1.055 * pow(x, vec3(1.0 / 2.4)) - 0.055, 12.92 * x, lessThanEqual(x, vec3(0.0031308)));
}

vec3 decodeSRGB(vec3 x) {
    return mix(pow((x + 0.055) / 1.055, vec3(2.4)), x / 12.92, lessThanEqual(x, vec3(0.04045)));
}

vec4 displayPixel(ivec2 px) {
    // Intermediate buffers hold premultiplied values in the scene's blending space.
    vec4 value = texelFetch(uSource, px, 0);
    float alpha = clamp(value.a, 0.0, 1.0);
    // Texture captures leave transfer encoding to the selected attachment.
    // Linear HDR samples must reach it without an intermediate display clamp.
    if (uDisplaySRGB == 2) return value;
    if (uDisplaySRGB == 3) return vec4(alpha > 0.0 ? value.rgb / alpha : vec3(0.0), alpha);
    if (uMode == 6 && uSRGBBlend == 0) {
        if (uDisplaySRGB == 0 && alpha >= 0.9999) {
            return vec4(clamp(encodeSRGB(value.rgb), 0.0, 1.0), alpha);
        }
        // Recover the stored sRGB byte before dividing. Hardware samplers can
        // approximate sRGB decoding, which is visible after division by a small alpha.
        vec3 stored = floor(encodeSRGB(value.rgb) * 255.0 + 0.5) / 255.0;
        value.rgb = decodeSRGB(stored);
    }
    // Production reads a UNorm root. At zero stored alpha Metal returns its stored
    // RGB bytes, including tiny linear values represented by the sRGB attachment.
    vec3 rgb = alpha > 1e-5 ? clamp(value.rgb / alpha, 0.0, 1.0) : (uMode == 6 ? value.rgb : vec3(0.0));
    if (uSRGBBlend == 0 && uDisplaySRGB == 0) rgb = encodeSRGB(rgb);
    if (uSRGBBlend != 0 && uDisplaySRGB != 0) rgb = decodeSRGB(rgb);
#ifdef RUNE_PREMULTIPLIED_CANVAS
    // The browser composites the canvas in sRGB. Premultiply the encoded color exactly once.
    if (uMode == 6) rgb *= alpha;
#endif
    return vec4(rgb, alpha);
}

void main() {
    if (uMode == 7) {
        outColor = uClearColor;
        return;
    }
    ivec2 px = ivec2(gl_FragCoord.xy);
#ifdef RUNE_ROOT_PASS
    outColor = displayPixel(px);
#else
    vec2 size = vec2(textureSize(uSource, 0));
    vec4 target = uTargetRect.z > 0.0 ? uTargetRect : vec4(0.0, 0.0, size);
    vec2 frag = target.xy + vec2(gl_FragCoord.x, target.w - gl_FragCoord.y);
    if (uMode == 0) {
        outColor = blur(px);
    } else if (uMode == 9) {
        outColor = vec4(shadowBlur(frag), 0.0, 0.0, 1.0);
    } else if (uMode == 10) {
        outColor = evaluateShadows(frag);
    } else if (uMode == 8) {
        outColor = progressiveGaussian(frag, size, false);
    } else if (uMode == 1) {
        outColor = layer(px, frag, size);
    } else if (uMode == 2) {
        vec2 halfSize = uRect.zw * 0.5;
        vec2 local = frag - uRect.xy - halfSize;
        vec4 sharp = texelFetch(uSource, px, 0);
        vec4 blurred = texelFetch(uBlurred, px, 0);
        if (uFilterTag == 1) blurred = filteredBackdrop(blurred);
        if (uFrameStyle != 0) {
            float d = frameBoxDistance(local, halfSize, uRadii);
            float coverage = clamp(0.5 - d, 0.0, 1.0) * frameCoverage(frag) * uPose.w;
            outColor = mix(sharp, blurred, clamp(coverage, 0.0, 1.0));
        } else {
            float coverage = clamp(0.5 - boxDistance(local, halfSize), 0.0, 1.0) * clipCoverage(frag);
            coverage *= uPose.w;
            outColor = mix(sharp, blurred, clamp(coverage, 0.0, 1.0));
        }
    } else if (uMode == 4) {
        outColor = min(vec4(1.0), texelFetch(uBlurred, px, 0) + layer(px, frag, size));
    } else if (uMode == 5) {
        vec4 source = uSourceRect.z > 0.0 ? uSourceRect : vec4(0.0, 0.0, size);
        ivec2 coord = ivec2(floor(frag - source.xy));
        bool inside = all(greaterThanEqual(coord, ivec2(0))) && all(lessThan(coord, ivec2(size)));
        outColor = inside ? texelFetch(uSource, ivec2(coord.x, int(size.y)-1-coord.y), 0) : vec4(0.0);
    } else {
        outColor = displayPixel(px);
    }
#endif
}

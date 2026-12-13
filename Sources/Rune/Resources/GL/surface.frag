// Byte-backed native surfaces. Planes retain their source encoding until after sampling.
uniform vec4 uSurface[13];
uniform vec4 uHDR;
uniform sampler2D uPlane0;
uniform sampler2D uPlane1;
out vec4 fragColor;

float cornerRadius(vec2 p, vec4 r) {
    return p.x > 0.0 ? (p.y > 0.0 ? r.z : r.y) : (p.y > 0.0 ? r.w : r.x);
}

float boxDistance(vec2 p, vec2 extent, vec4 radii) {
    float signedRadius = cornerRadius(p, radii);
    float r = min(abs(signedRadius), min(extent.x, extent.y));
    vec2 q = abs(p) - extent + r;
    if (signedRadius >= 0.0) return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    float e = 1.52866483 * r;
    vec2 d = abs(p) - extent;
    vec2 v = d + e;
    if (min(v.x, v.y) <= 0.0) return max(d.x, d.y);
    float u = atan(v.y, v.x) * (4.0 / 3.14159265) - 1.0;
    float u2 = u*u;
    return length(v) - e * (1.14602295 + u2 * (-0.37573161 + u2 * (0.30796609 - 0.07724354 * u2)));
}

float clipRamp(float d, float fade) {
    if (fade == 0.0) return clamp(d + 0.5, 0.0, 1.0);
    float t = clamp(d / abs(fade), 0.0, 1.0);
    return fade < 0.0 ? t : t*t*(3.0 - 2.0*t);
}

float maskAt(vec2 p) {
    vec4 clip = uSurface[4];
    if (!(clip.z > clip.x && clip.w > clip.y)) return 0.0;
    vec4 hard = vec4(p - clip.xy, clip.zw - p);
    float mask = 1.0;
    for (int i = 0; i < 4; ++i) {
        float width = uSurface[10][i];
        float offset = uSurface[11][i];
        float edge = clipRamp(hard[i], width);
        if (offset >= 1.0) edge = clipRamp(hard[i], 0.0);
        else if (offset > 0.0) edge = min(clipRamp(hard[i], 0.0), clipRamp(hard[i] + offset * abs(width), width));
        mask *= edge;
    }
    if (any(notEqual(uSurface[12], vec4(0.0)))) {
        vec2 extent = (clip.zw - clip.xy) * 0.5;
        mask *= clamp(0.5 - boxDistance(p - clip.xy - extent, extent, uSurface[12]), 0.0, 1.0);
    }
    vec4 fade = uSurface[5];
    if (fade.z != 0.0) {
        float d = dot(p - uSurface[6].xy, fade.xy) * fade.z;
        mask *= mix(fade.w, 1.0, clamp(d, 0.0, 1.0));
    }
    vec4 node = uSurface[1];
    vec2 extent = node.zw * 0.5;
    return mask * clamp(0.5 - boxDistance(p - node.xy - extent, extent, uSurface[3]), 0.0, 1.0);
}

vec3 bt709Decode(vec3 x) {
    return mix(pow((x + 0.099) / 1.099, vec3(1.0 / 0.45)), x / 4.5, lessThan(x, vec3(0.081)));
}

vec3 srgbEncode(vec3 x) {
    vec3 v = clamp(x, vec3(0.0), vec3(1.0));
    return mix(1.055 * pow(max(v, vec3(0.0031308)), vec3(1.0 / 2.4)) - 0.055,
               v * 12.92, lessThanEqual(v, vec3(0.0031308)));
}

// SMPTE ST 2084, with 203 cd/m² reference white.
float pqToEDR(float value) {
    if (value <= 0.0) return 0.0;
    if (value >= 1.0) return 10000.0 / 203.0;
    float p = pow(value, 1.0 / 78.84375);
    float n = max(p - 0.8359375, 0.0);
    float d = max(18.8515625 - 18.6875 * p, 1e-30);
    return n > 0.0 ? pow(n / d, 1.0 / 0.1593017578125) * (10000.0 / 203.0) : 0.0;
}

float edrToPQ(float value) {
    if (value <= 0.0) return 0.0;
    if (value >= 10000.0 / 203.0) return 1.0;
    float p = pow(value * (203.0 / 10000.0), 0.1593017578125);
    return pow((0.8359375 + 18.8515625 * p) / (1.0 + 18.6875 * p), 78.84375);
}

vec3 hlgToEDR(vec3 x, int flags) {
    vec3 lo = (x * x) / 3.0;
    vec3 hi = (exp((x - 0.55991073) / 0.17883277) + 0.28466892) / 12.0;
    vec3 scene = mix(hi, lo, lessThanEqual(x, vec3(0.5)));
    vec3 weights = vec3(0.2126, 0.7152, 0.0722);
    if ((flags & 8) != 0) weights = vec3(0.2627, 0.6780, 0.0593);
    else if ((flags & 2) != 0) weights = vec3(0.22897456, 0.69173852, 0.07928691);
    float luma = dot(weights, scene);
    return luma > 0.0 ? scene * (pow(luma, 0.2) * 4.922419) : vec3(0.0);
}

// BT.2390 section 5.4.1. Compress the source-gamut peak with one shared RGB scale.
vec3 toneMapBT2390(vec3 rgb, vec4 hdr) {
    float peak = max(rgb.r, max(rgb.g, rgb.b));
    if (peak <= 0.0) return vec3(0.0);
    float mapped = min(peak, hdr.y);
    if (hdr.x > hdr.y && hdr.z > 0.0) {
        float value = min(edrToPQ(peak) / hdr.z, 1.0);
        float target = hdr.w / hdr.z;
        float knee = max(1.5 * target - 0.5, 0.0);
        if (value > knee && knee < 1.0) {
            float t = (value - knee) / (1.0 - knee);
            float t2 = t * t, t3 = t2 * t;
            value = (2.0 * t3 - 3.0 * t2 + 1.0) * knee + (t3 - 2.0 * t2 + t) * (1.0 - knee)
                  + (3.0 * t2 - 2.0 * t3) * target;
        }
        mapped = min(pqToEDR(value * hdr.z), hdr.y);
    }
    return rgb * (mapped / peak);
}

vec3 toSRGBPrimaries(vec3 c, int flags) {
    if ((flags & 8) != 0) return vec3(
        1.660491 * c.r - 0.5876411 * c.g - 0.07284986 * c.b,
        -0.12455048 * c.r + 1.1328999 * c.g - 0.008349422 * c.b,
        -0.018150764 * c.r - 0.1005789 * c.g + 1.1187297 * c.b);
    if ((flags & 2) != 0) return vec3(
        1.2249402 * c.r - 0.22494018 * c.g,
        -0.042056955 * c.r + 1.042057 * c.g,
        -0.019637555 * c.r - 0.07863605 * c.g + 1.0982736 * c.b);
    return c;
}

vec3 workingRGB(vec3 rgb, int flags, int mode, vec4 hdr) {
    vec3 x = clamp(rgb, vec3(0.0), vec3(1.0));
    if (mode == 2 && (flags & 10) == 0) return x;
    vec3 lin;
    if (mode == 4 || mode == 5) lin = rgb;
    else if (mode == 6 || mode == 7)
        lin = toneMapBT2390(vec3(pqToEDR(x.r), pqToEDR(x.g), pqToEDR(x.b)), hdr);
    else if (mode == 8 || mode == 9) lin = toneMapBT2390(hlgToEDR(x, flags), hdr);
    else if (mode == 0 || mode == 2)
        lin = mix(pow((x + 0.055) / 1.055, vec3(2.4)), x / 12.92, lessThanEqual(x, vec3(0.04045)));
    else lin = bt709Decode(x);
    lin = toSRGBPrimaries(lin, flags);
    if (mode == 2 || mode == 3 || mode == 5 || mode == 7 || mode == 9) return srgbEncode(lin);
    return lin;
}

vec3 ycbcrRGB(float y, vec2 cbcr, int flags) {
    float kr = 0.299, kb = 0.114;
    if ((flags & 4) != 0) { kr = 0.2627; kb = 0.0593; }
    else if ((flags & 1) != 0) { kr = 0.2126; kb = 0.0722; }
    float r = y + 2.0 * (1.0 - kr) * cbcr.y;
    float b = y + 2.0 * (1.0 - kb) * cbcr.x;
    float g = (y - kr * r - kb * b) / (1.0 - kr - kb);
    return vec3(r, g, b);
}

vec4 convertSample(vec4 plane0, vec4 plane1) {
    vec4 color = uSurface[7];
    int format = int(color.x + 0.5);
    int flags = int(color.y + 0.5);
    vec3 rgb = format == 0 ? plane0.bgr : plane0.rgb;
    float alpha = plane0.a;
    if (format == 1 || format == 2 || format == 5 || format == 6) {
        float y = plane0.r;
        vec2 cbcr = plane1.rg - 128.0 / 255.0;
        if (format == 1) {
            y = (y - 16.0 / 255.0) * (255.0 / 219.0);
            cbcr *= 255.0 / 224.0;
        } else if (format == 5 || format == 6) {
            // Weighted sums of the filtered bytes recover the 16-bit words.
            vec2 weights = vec2(255.0, 65280.0);
            y = dot(plane0.rg, weights);
            cbcr = vec2(dot(plane1.rg, weights), dot(plane1.ba, weights)) - 32768.0;
            y = format == 5 ? (y - 4096.0) / 56064.0 : y / 65472.0;
            cbcr /= format == 5 ? 57344.0 : 65472.0;
        }
        rgb = ycbcrRGB(y, cbcr, flags);
        alpha = 1.0;
    }
    return vec4(workingRGB(rgb, flags, int(color.z + 0.5), uHDR) * alpha, alpha);
}

void main() {
    vec2 p = vec2(gl_FragCoord.x, uSurface[0].y - gl_FragCoord.y) + uSurface[0].zw;
    vec4 image = uSurface[2];
    vec2 local = p - image.xy;
    if (any(lessThan(local, vec2(0.0))) || any(greaterThanEqual(local, image.zw))) discard;
    float mask = maskAt(p) * uSurface[7].w;
    if (mask <= 0.0) discard;
    // An independent video visual is below this premultiplied UI. The host
    // uses destination-out blending, without importing the decoder texture.
    if (uSurface[7].x < 0.0) {
        fragColor = vec4(0.0, 0.0, 0.0, mask);
        return;
    }
    if (uSurface[8].w > 0.5) local.x = image.z - local.x;
    vec4 orient = uSurface[9];
    mat2 matrix = mat2(orient.xz, orient.yw);
    vec2 size = abs(orient.xz) * image.z + abs(orient.yw) * image.w;
    vec2 bufferPixel = matrix * (local - image.zw * 0.5) + size * 0.5;
    bool planar = uSurface[7].x == 1.0 || uSurface[7].x == 2.0 || uSurface[7].x >= 5.0;
    vec2 cropOrigin = uSurface[6].zw;
    vec2 coded = vec2(textureSize(uPlane0, 0));
    vec2 cropSize = uSurface[8].y == 0.0 ? coded : abs(uSurface[8].yz);
    vec4 texel = vec4(0.0);
    if (uSurface[8].x > 0.5) {
        ivec2 coord = ivec2(cropOrigin) + clamp(ivec2(floor(bufferPixel)), ivec2(0), ivec2(cropSize) - 1);
        vec4 chroma = planar ? texelFetch(uPlane1, coord / 2, 0) : vec4(0.0);
        texel = convertSample(texelFetch(uPlane0, coord, 0), chroma);
    } else {
        vec2 divisor = max(size, vec2(1.0));
        vec2 uv = bufferPixel / divisor;
        ivec2 taps = clamp(ivec2(ceil(uSurface[8].yz / divisor)), ivec2(1), ivec2(8));
        for (int y = 0; y < taps.y; ++y) for (int x = 0; x < taps.x; ++x) {
            vec2 offset = ((vec2(x,y) + 0.5) / vec2(taps) - 0.5) / divisor;
            vec2 coord = uv + offset;
            if (any(notEqual(cropSize, coded))) {
                coord = (cropOrigin + clamp(coord * cropSize, vec2(0.5), cropSize - 0.5)) / coded;
            }
            if (uSurface[8].y <= 0.0) {
                ivec2 xy = ivec2(clamp(floor(coord * coded), vec2(0.0), coded - 1.0));
                vec4 chroma = planar ? texelFetch(uPlane1, xy / 2, 0) : vec4(0.0);
                texel += convertSample(texelFetch(uPlane0, xy, 0), chroma);
            } else {
                vec4 chroma = planar ? textureLod(uPlane1, coord, 0.0) : vec4(0.0);
                texel += convertSample(textureLod(uPlane0, coord, 0.0), chroma);
            }
        }
        texel /= float(taps.x * taps.y);
    }
    if ((int(uSurface[7].y + 0.5) & 64) != 0) {
        int mode = int(uSurface[7].z + 0.5);
        if (mode == 2 || mode == 3 || mode == 5 || mode == 7 || mode == 9) {
            texel.rgb = max(vec3(texel.a) - texel.rgb, vec3(0.0));
        } else if (texel.a > 0.0) {
            vec3 inv = 1.0 - srgbEncode(texel.rgb / texel.a);
            texel.rgb = texel.a * mix(pow((inv + 0.055) / 1.055, vec3(2.4)),
                                     inv / 12.92, lessThanEqual(inv, vec3(0.04045)));
        }
    }
    fragColor = texel * mask;
}

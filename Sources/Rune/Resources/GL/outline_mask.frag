// QueuedOutlineFill.instance covers its integer atlas placement and transparent
// gutter. The cropped ink rectangle is integral and has no opacity or fade.
flat in vec4 vRect;
flat in vec4 vRadii;
flat in vec4 vBorder;
flat in vec4 vClip;
out float mask;

// One call site per curve algorithm, including grouped native glyphs. Keeping
// the tile and individual cases in one loop avoids inlining both band walks
// twice in the R8 fragment program.
float mask_coverage(vec2 pixel) {
    uint record = uint(vBorder.x);
    uint mode = uint(vBorder.w + 0.5);
    bool tile = mode == 4u;
    uint count = tile ? min(outline_texel(record).x, 64u) : 1u;
    vec2 p = pixel - vRadii.xy;
    uint destination = 0u;
    for (uint i = 0u; i < count; ++i) {
        uint shape = record, hint = uint(vBorder.y);
        float scale = vRadii.z, radius = vBorder.z;
        uint gmode = mode;
        vec2 local;
        int chIdx = 0;
        if (tile) {
            uint offset = record + 1u + 3u * i;
            vec4 rect = vec4(outline_texel(offset));
            if (any(lessThan(p, rect.xy)) || any(greaterThanEqual(p, rect.xy + rect.zw))) continue;
            vec4 transform = uintBitsToFloat(outline_texel(offset + 1u));
            uvec4 glyph = outline_texel(offset + 2u);
            shape = glyph.x;
            hint = glyph.y;
            gmode = glyph.z;
            if (gmode == 10u || gmode == 11u || gmode == 12u) {
                int tileCol = int(floor(p.x));
                chIdx = tileCol % 3;
                if (chIdx < 0) { chIdx += 3; }
                float logicalX = float((tileCol - chIdx) / 3) + 0.5;
                local = vec2(logicalX - transform.x / 3.0, transform.y - p.y);
            } else {
                bool horiz3 = (gmode == 3u || gmode == 5u || gmode == 6u);
                bool vert3 = (gmode == 7u || gmode == 8u || gmode == 9u);
                local = vec2((p.x - transform.x) / (horiz3 ? 3.0 : 1.0),
                             (transform.y - p.y) / (vert3 ? 3.0 : 1.0));
            }
            scale = transform.z;
            radius = transform.w;
        } else {
            if (gmode == 10u || gmode == 11u || gmode == 12u) {
                float dstOriginX = vRect.x + 1.0;
                int tileCol = int(floor(pixel.x - dstOriginX));
                chIdx = tileCol % 3;
                if (chIdx < 0) { chIdx += 3; }
                float logicalX = float((tileCol - chIdx) / 3) + 0.5;
                float penLogicalX = (vRadii.x - dstOriginX) / 3.0;
                local = vec2(logicalX - penLogicalX, vRadii.y - pixel.y);
            } else {
                bool horiz3 = (gmode == 3u || gmode == 5u || gmode == 6u);
                bool vert3 = (gmode == 7u || gmode == 8u || gmode == 9u);
                local = vec2(p.x / (horiz3 ? 3.0 : 1.0), -p.y / (vert3 ? 3.0 : 1.0));
            }
        }
        bool is2d = (gmode == 10u || gmode == 11u || gmode == 12u);
        bool slug = gmode == 1u;
        float coverage;
#ifdef RUNE_UNIT_WINFOIL
        if (is2d) {
            vec4 ch = (chIdx == 0) ? uSubpixelGeom[0] : ((chIdx == 1) ? uSubpixelGeom[1] : uSubpixelGeom[2]);
            float strength = clamp(uSubpixelGeom[3].x, 0.0, 1.0);
            coverage = outline_2d_channel(shape, 0u, local, 1.0, 0.0, 0.5, ch, strength, false, false, gmode - 10u);
        } else if (gmode == 5u || gmode == 6u) {
            coverage = outline_fir_sample(shape, 0u, local, 1.0, 0.0, 0.5, false, gmode == 5u ? 1u : 2u);
        } else if (gmode == 8u || gmode == 9u) {
            coverage = outline_fir_sample(shape, 0u, local, 1.0, 0.0, 0.5, true, gmode == 8u ? 1u : 2u);
        } else {
            coverage = outline_coverage(shape, 0u, local, 1.0, 0.0, 0.5, 0.5);
        }
#else
        if (is2d) {
            vec4 ch = (chIdx == 0) ? uSubpixelGeom[0] : ((chIdx == 1) ? uSubpixelGeom[1] : uSubpixelGeom[2]);
            float strength = clamp(uSubpixelGeom[3].x, 0.0, 1.0);
            coverage = outline_2d_channel(shape, hint, local, scale, radius, 0.5, ch, strength, false, false, gmode - 10u);
        } else if (gmode == 5u || gmode == 6u) {
            coverage = outline_fir_sample(shape, hint, local, scale, radius, 0.5, false, gmode == 5u ? 1u : 2u);
        } else if (gmode == 8u || gmode == 9u) {
            coverage = outline_fir_sample(shape, hint, local, scale, radius, 0.5, true, gmode == 8u ? 1u : 2u);
        } else {
            coverage = slug ? outline_slug(shape, hint, local, scale, radius, 0.5)
                            : outline_coverage(shape, hint, local, scale, radius, 0.5, 0.5);
        }
#endif
        if (!tile) return coverage;
        uint source = uint(roundEven(clamp(coverage, 0.0, 1.0) * 255.0));
        destination = source + (destination * (255u - source) + 127u) / 255u;
        if (destination == 255u) break;
    }
    return float(destination) / 255.0;
}

void main() {
    vec2 pixel = gl_FragCoord.xy;
    if (any(lessThan(pixel, vRect.xy)) || any(greaterThanEqual(pixel, vRect.xy + vRect.zw))) discard;
    mask = 0.0;
    if (all(greaterThanEqual(pixel, vClip.xy)) && all(lessThan(pixel, vClip.zw))) {
        float coverage = mask_coverage(pixel);
        mask = roundEven(clamp(coverage, 0.0, 1.0) * 255.0) / 255.0;
    }
}

// Root-level A8 glyphs. Integer texture origins and style indices retain every
// bit of the ordinary shader's inputs while reducing the vertex stride to 24.
#ifndef RUNE_VERTEX_ID
#define RUNE_VERTEX_ID gl_VertexID
#endif
layout(location = 0) in vec4 aRect;
layout(location = 1) in uvec2 aUV;
layout(location = 2) in uint aStyle;
struct GlyphStyle {
    vec4 fill;
    vec4 clip;
    uvec4 fade;
    vec4 gammaAndPad;
};
layout(std140) uniform GlyphStyleBlock {
    GlyphStyle styles[64];
};
uniform vec2 uViewport;
uniform vec2 uOrigin;
out vec2 vPoint;
flat out vec4 vRect;
flat out vec4 vRadii;
flat out vec4 vFill;
flat out vec4 vParams;
flat out vec4 vUV;
flat out vec4 vClip;
flat out vec4 vBorder;
flat out uvec4 vFade;

void main() {
    GlyphStyle style = styles[min(aStyle, 63u)];
    vRect = aRect;
#ifdef RUNE_ATLAS_LCD
    vRadii = vec4(max(1.0, style.gammaAndPad.y), 0.0, 0.0, 0.0);
#else
    vRadii = vec4(0.0);
#endif
    vBorder = vec4(0.0);
    vFade = style.fade;
    vFill = style.fill;
    vClip = style.clip;
    vUV = vec4(vec2(aUV), 0.0, 0.0);
    vParams = vec4(0.0, 2.0, 0.0, style.gammaAndPad.x);
    // Match the expanded half-pixel edge coverage of frame.vert exactly.
    vec2 lo = aRect.xy - 1.0;
    vec2 hi = lo + aRect.zw + 2.0;
    // Keep a one-pixel fringe for antialiased clip edges. Huge clip
    // sentinels retain their original vertex positions.
    bool clipFinite = all(lessThan(floatBitsToUint(style.clip) & uvec4(0x7F800000u), uvec4(0x71000000u)));
    bool quadFinite = all(lessThan(floatBitsToUint(vec4(lo, hi)) & uvec4(0x7F800000u), uvec4(0x7F800000u)));
    if (clipFinite && quadFinite) {
        if (any(lessThanEqual(style.clip.zw, style.clip.xy))) {
            hi = lo;
        } else {
            lo = max(lo, style.clip.xy - 1.0);
            hi = min(hi, style.clip.zw + 1.0);
            if (any(lessThanEqual(hi, lo))) hi = lo;
        }
    }
    vec2 corner = vec2(float(RUNE_VERTEX_ID & 1), float((RUNE_VERTEX_ID >> 1) & 1));
    vPoint = mix(lo, hi, corner);
    gl_Position = vec4(((vPoint - uOrigin) / uViewport * 2.0 - 1.0) * vec2(1.0, -1.0), 0.0, 1.0);
}

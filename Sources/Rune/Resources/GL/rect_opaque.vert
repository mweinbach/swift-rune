// 128-byte RenderInstance. Admitted rectangles and clips are integer-aligned.
// Clip the quad itself, avoiding any coverage or texture work in the fragment.
layout(location = 0) in vec4 aRect;
layout(location = 2) in vec4 aFill;
layout(location = 6) in vec4 aClip;
uniform vec2 uViewport;
uniform vec2 uOrigin;
uniform vec4 uPoseProjection;
flat out vec4 vFill;
void main() {
    vec2 origin = uOrigin + uPoseProjection.xy;
    vec2 lo = max(max(aRect.xy, aClip.xy) - origin, vec2(0.0));
    vec2 hi = min(min(aRect.xy + aRect.zw, aClip.zw) - origin, ceil(uViewport));
    if (any(lessThanEqual(hi, lo)) || any(lessThanEqual(uViewport, vec2(0.0)))) hi = lo;
    vec2 corner = vec2(float(gl_VertexID & 1), float(gl_VertexID >> 1));
    vec2 pos = mix(lo, hi, corner);
    gl_Position = vec4((pos / max(uViewport, vec2(1.0)) * 2.0 - 1.0) * vec2(1.0, -1.0), 0.0, 1.0);
    vFill = aFill;
}

// Circular corners, flat color and uniform borders. The shared vertex
// shader also limits the generated quad to any packed border strip.
uniform vec2 uViewport;
uniform vec2 uOrigin;
uniform vec4 uPoseProjection;
uniform int uSRGBBlend;
uniform int uInLayer;
flat in vec4 vRect;
flat in vec4 vRadii;
flat in vec4 vFill;
flat in vec4 vBorder;
flat in vec4 vParams;
flat in vec4 vClip;
out vec4 outColor;
void main() {
    vec2 screen = vec2(gl_FragCoord.x, uViewport.y - gl_FragCoord.y) + uOrigin + uPoseProjection.xy;
    vec4 hard = clamp(vec4(screen - vClip.xy, vClip.zw - screen) + 0.5, 0.0, 1.0);
    float clip = hard.x * hard.y * hard.z * hard.w;
    if (clip <= 0.0 || any(lessThanEqual(vClip.zw, vClip.xy))) {
        outColor = vec4(0.0);
        return;
    }
    vec2 halfSize = vRect.zw * 0.5;
    vec2 p = screen - (vRect.xy + halfSize);
    float radius = p.x > 0.0 ? (p.y > 0.0 ? vRadii.z : vRadii.y)
                             : (p.y > 0.0 ? vRadii.w : vRadii.x);
    radius = min(radius, min(halfSize.x, halfSize.y));
    vec2 q = abs(p) - halfSize + vec2(radius);
    float d = min(max(q.x, q.y), 0.0) + length(max(q, vec2(0.0))) - radius;
    float soft = max(vParams.z, 0.5) * 2.0;
    float bw = vParams.x;
    float cov = clamp(0.5 - d / soft, 0.0, 1.0);
    vec4 col;
    if (bw > 0.0) {
        float ring = max(cov - clamp(0.5 - (d + bw) / soft, 0.0, 1.0), 0.0);
        float hide = clamp(vBorder.a / clamp(vParams.w, 1e-6, 1.0), 0.0, 1.0);
        bool shrink = any(notEqual(vRadii, vec4(0.0))) && hide > 0.999;
        float under = clamp(0.5 - (d + (shrink ? bw * 0.5 : 0.0)) / soft, 0.0, 1.0);
        col = vBorder * ring + vFill * (under * (1.0 - hide * ring));
    } else {
        col = vFill * cov;
    }
    vec4 source = col * clip;
    if (uSRGBBlend != 0 && uInLayer == 0 && bw == 0.0 && vFill.a > 0.0 && vFill.a < 1.0) {
        source = roundEven(clamp(source, 0.0, 1.0) * 255.0) / 255.0;
    }
    outColor = uInLayer == 0 ? clamp(source, 0.0, 1.0) : source;
}

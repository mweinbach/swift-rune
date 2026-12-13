/// Native equivalents of the web pass shaders. The two native backends
/// share arithmetic and differ only in resource bindings and sample syntax.
internal struct GradeShader {
    var helpers = ""
    var body: String

    static let glVertex = """
    out vec2 gradeUV;
    void main() {
        gradeUV = vec2(gl_VertexID & 1, (gl_VertexID >> 1) & 1);
        gl_Position = vec4(gradeUV * 2.0 - 1.0, 0.0, 1.0);
    }
    """

    var glFragment: String {
        """
        layout(std140) uniform RunePass {
            vec4 v0; vec4 v1; vec4 v2; vec4 v3; uvec4 u0;
        } u;
        uniform sampler2D uTex0;
        uniform sampler2D uTex1;
        in vec2 gradeUV;
        out vec4 gradeResult;
        #define GRADE_SAMPLE(t, p) textureLod(t, p, 0.0)
        #define GRADE_TEXTURE sampler2D
        #define GRADE_FETCH(t, p) texelFetch(t, p, 0)
        #define GRADE_WIDTH(t) textureSize(t, 0).x
        #define GRADE_PACKED_P010 1
        \(helpers)
        vec4 gradePixel(vec2 uv, vec2 position) {
            \(body)
        }
        void main() { gradeResult = gradePixel(gradeUV, gl_FragCoord.xy); }
        """
    }

    var metal: String {
        """
        #include <metal_stdlib>
        using namespace metal;
        struct GradeUniforms {
            float4 v0; float4 v1; float4 v2; float4 v3; uint4 u0;
        };
        struct GradeVertex { float4 pos [[position]]; float2 uv; };
        vertex GradeVertex gradeVertex(uint vid [[vertex_id]]) {
            float2 uv = float2(vid & 1u, (vid >> 1u) & 1u);
            return {float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0), uv};
        }
        #define vec2 float2
        #define vec3 float3
        #define vec4 float4
        #define ivec2 int2
        #define ivec3 int3
        #define uvec2 uint2
        #define GRADE_SAMPLE(t, p) t.sample(gradeLinear, p, level(0.0))
        #define GRADE_TEXTURE texture2d<float>
        #define GRADE_FETCH(t, p) t.read(uint2(p))
        #define GRADE_WIDTH(t) int(t.get_width())
        #define GRADE_PACKED_P010 0
        \(helpers)
        fragment float4 gradeFragment(GradeVertex input [[stage_in]],
                                      constant GradeUniforms& u [[buffer(0)]],
                                      texture2d<float> uTex0 [[texture(0)]],
                                      texture2d<float> uTex1 [[texture(1)]],
                                      sampler gradeLinear [[sampler(0)]]) {
            float2 uv = input.uv;
            float2 position = input.pos.xy;
            \(body)
        }
        """
    }

    static func builtin(_ pass: BuiltInPass) -> Self {
        switch pass {
        case .blit: return Self(body: "return GRADE_SAMPLE(uTex0, uv);")
        case .primary, .cdl:
            let transform: String
            if pass == .primary {
                transform = """
                vec3 c = src.rgb * u.v0.w * u.v3.xyz;
                c = c * u.v2.xyz + u.v0.xyz * (vec3(1.0) - c);
                vec3 power = u.v1.xyz;
                float sat = u.v3.w;
                """
            } else {
                transform = """
                vec3 c = max(src.rgb * u.v0.xyz + u.v1.xyz, vec3(0.0));
                vec3 power = u.v2.xyz;
                float sat = u.v0.w;
                """
            }
            let contrast = pass == .primary
                ? "if (abs(u.v1.w - 1.0) > 1e-6) c = (c - u.v2.w) * u.v1.w + u.v2.w;" : ""
            return Self(body: """
                vec4 src = GRADE_SAMPLE(uTex0, uv);
                \(transform)
                for (int i = 0; i < 3; i++) {
                    if (abs(power[i] - 1.0) > 1e-6 && c[i] != 0.0)
                        c[i] = sign(c[i]) * pow(abs(c[i]), power[i]);
                }
                \(contrast)
                if (abs(sat - 1.0) > 1e-6) {
                    float y = dot(c, vec3(0.2126, 0.7152, 0.0722));
                    c = y + (c - y) * sat;
                }
                return vec4(c, src.a);
                """)
        case .grain:
            return Self(helpers: """
                uint gradeHash(uint v) {
                    uint state = v * 747796405u + 2891336453u;
                    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
                    return (word >> 22u) ^ word;
                }
                float gradeNoise(uvec2 cell, uint seed, uint channel) {
                    uint s = seed + channel * 2654435761u;
                    uint a = gradeHash(cell.x ^ gradeHash(cell.y ^ gradeHash(s)));
                    uint b = gradeHash(a ^ 0x9e3779b9u);
                    float x = float(a & 0xffffffu) * (1.0 / 16777215.0);
                    float y = float(b & 0xffffffu) * (1.0 / 16777215.0);
                    return x + y - 1.0;
                }
                """, body: """
                vec4 src = GRADE_SAMPLE(uTex0, uv);
                uvec2 cell = uvec2(floor(floor(position) * u.v0.y));
                vec3 n = vec3(gradeNoise(cell, u.u0.x, 0u));
                if (u.u0.y == 0u) {
                    n.g = gradeNoise(cell, u.u0.x, 1u);
                    n.b = gradeNoise(cell, u.u0.x, 2u);
                }
                float y = clamp(dot(src.rgb, vec3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
                float strength = u.v0.x * 0.12 * mix(4.0 * y * (1.0 - y), 1.0, u.v0.z);
                return vec4(src.rgb + n * strength, src.a);
                """)
        case .blur:
            return Self(body: """
                int radius = int(u.u0.x);
                float sum = 0.0;
                vec4 result = vec4(0.0);
                for (int i = -radius; i <= radius; i++) {
                    float v = float(i);
                    float weight = exp(-(v * v) * u.v0.z);
                    vec2 p = clamp(uv + v * u.v0.xy, u.v1.xy, u.v1.zw);
                    result += GRADE_SAMPLE(uTex0, p) * weight;
                    sum += weight;
                }
                return result / max(sum, 1e-6);
                """)
        case .wipe:
            return Self(body: """
                vec4 a = GRADE_SAMPLE(uTex0, uv);
                vec4 b = GRADE_SAMPLE(uTex1, uv);
                if (u.u0.y != 0u) { vec4 t = a; a = b; b = t; }
                uint mode = u.u0.x;
                if (mode == 3u) return mix(a, b, u.v0.x);
                if (mode == 4u) return vec4(abs(a.rgb - b.rgb) * u.v0.w, max(a.a, b.a));
                float d = uv.x - u.v0.x;
                if (mode == 1u) d = uv.y - u.v0.x;
                if (mode == 2u) d = dot(uv - vec2(u.v0.x, 0.5), u.v1.xy);
                float f = u.v0.y * 0.5;
                float t = u.v0.y <= 1e-6 ? step(0.0, d) : smoothstep(-f, f, d);
                vec4 c = mix(a, b, t);
                if (u.v0.z > 1e-6 && abs(d) <= 0.5 * u.v0.z) c = mix(c, vec4(u.v2.rgb, 1.0), u.v2.a);
                return c;
                """)
        case .lutTrilinear, .lutTetrahedral:
            return lut(tetrahedral: pass == .lutTetrahedral)
        case .ingest, .external:
            return ingest(external: pass == .external)
        }
    }

    /// The native pass API binds 2D textures. Independent, integer-addressed
    /// blue slices preserve the exact 3D interpolation at tile boundaries.
    private static func lut(tetrahedral: Bool) -> Self {
        let interpolation = tetrahedral ? """
            ivec3 order;
            if (f.x >= f.y) {
                order = f.y >= f.z ? ivec3(0,1,2) : (f.x >= f.z ? ivec3(0,2,1) : ivec3(2,0,1));
            } else {
                order = f.z > f.y ? ivec3(2,1,0) : (f.z > f.x ? ivec3(1,2,0) : ivec3(1,0,2));
            }
            ivec3 corner = lo;
            corner[order.x] = hi[order.x];
            vec3 c1 = gradeAt(uTex1, corner, n);
            corner[order.y] = hi[order.y];
            vec3 c2 = gradeAt(uTex1, corner, n);
            vec3 result = a + f[order.x]*(c1-a) + f[order.y]*(c2-c1) + f[order.z]*(b-c2);
            """ : """
            vec3 c00 = mix(a, gradeAt(uTex1, ivec3(hi.x, lo.y, lo.z), n), f.x);
            vec3 c10 = mix(gradeAt(uTex1, ivec3(lo.x, hi.y, lo.z), n),
                           gradeAt(uTex1, ivec3(hi.x, hi.y, lo.z), n), f.x);
            vec3 c01 = mix(gradeAt(uTex1, ivec3(lo.x, lo.y, hi.z), n),
                           gradeAt(uTex1, ivec3(hi.x, lo.y, hi.z), n), f.x);
            vec3 c11 = mix(gradeAt(uTex1, ivec3(lo.x, hi.y, hi.z), n), b, f.x);
            vec3 result = mix(mix(c00, c10, f.y), mix(c01, c11, f.y), f.z);
            """
        return Self(helpers: """
            vec3 gradeAt(GRADE_TEXTURE t, ivec3 p, int n) {
                int columns = GRADE_WIDTH(t) / n;
                ivec2 q = p.xy + ivec2(p.z % columns, p.z / columns) * n;
                return GRADE_FETCH(t, q).rgb;
            }
            """, body: """
            vec4 src = GRADE_SAMPLE(uTex0, uv);
            int n = int(u.u0.x);
            vec3 p = clamp((src.rgb - u.v0.xyz) * u.v1.xyz, vec3(0.0), vec3(1.0)) * float(n-1);
            ivec3 lo = ivec3(floor(p));
            ivec3 hi = min(lo + ivec3(1), ivec3(n-1));
            vec3 f = p - vec3(lo);
            vec3 a = gradeAt(uTex1, lo, n);
            vec3 b = gradeAt(uTex1, hi, n);
            \(interpolation)
            return vec4(mix(src.rgb, result, u.v0.w), src.a);
            """)
    }

    /// Imported frames decode to extended linear RGB without display tone
    /// mapping. External texture views instead use the selected target gamut
    /// and transfer function, and leave packed RGBA channels untouched.
    private static func ingest(external: Bool) -> Self {
        let coordinates = external ? """
            vec2 p = vec2(dot(u.v0.xy, uv), dot(u.v0.zw, uv)) + vec2(u.v1.w, u.v2.w);
            """ : """
            vec2 center = uv - vec2(0.5);
            if (u.v2.x > 0.5) center.x = -center.x;
            vec2 q = vec2(dot(u.v0.xy, center), dot(u.v0.zw, center)) + vec2(0.5);
            vec2 p = u.v1.xy + clamp(q, vec2(0.0), vec2(1.0)) * u.v1.zw;
            """
        let conversion = external ? """
            if (fmt == 0u) return vec4(rgb, alpha);
            vec3 linearColor = gradeDecode(rgb, u.u0.z, flags);
            rgb = u.v1.rgb * linearColor.r + u.v2.rgb * linearColor.g + u.v3.rgb * linearColor.b;
            if (u.u0.w != 0u) {
                for (int i = 0; i < 3; i++)
                    rgb[i] = rgb[i] < 0.0031308 ? 12.92 * rgb[i] : 1.055 * pow(rgb[i], 1.0 / 2.4) - 0.055;
            }
            """ : """
            if (u.u0.w != 0u) return vec4(rgb, alpha);
            if (u.u0.z != 2u) rgb = clamp(rgb, vec3(0.0), vec3(1.0));
            vec3 c = gradeDecode(rgb, u.u0.z, flags);
            if ((flags & 8u) != 0u) {
                rgb = vec3(1.660491*c.r - 0.5876411*c.g - 0.07284986*c.b,
                          -0.12455048*c.r + 1.1328999*c.g - 0.008349422*c.b,
                          -0.018150764*c.r - 0.1005789*c.g + 1.1187297*c.b);
            } else if ((flags & 2u) != 0u) {
                rgb = vec3(1.2249402*c.r - 0.22494018*c.g,
                          -0.042056955*c.r + 1.042057*c.g,
                          -0.019637555*c.r - 0.07863605*c.g + 1.0982736*c.b);
            } else rgb = c;
            """
        return Self(helpers: """
            vec3 gradeDecode(vec3 encoded, uint mode, uint flags) {
                vec3 result = encoded;
                if (mode == 2u) return result;
                for (int i = 0; i < 3; i++) {
                    float x = encoded[i];
                    if (mode == 0u) {
                        result[i] = x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4);
                    } else if (mode == 1u) {
                        result[i] = x < 0.081 ? x / 4.5 : pow((x + 0.099) / 1.099, 1.0 / 0.45);
                    } else if (mode == 3u) {
                        float p = pow(max(x, 1e-30), 1.0 / 78.84375);
                        float num = max(0.0, p - 0.8359375);
                        float den = max(1e-30, 18.8515625 - 18.6875 * p);
                        float y = num <= 0.0 ? 0.0 : pow(num / den, 1.0 / 0.1593017578125);
                        result[i] = (x >= 1.0 ? 1.0 : y) * (10000.0 / 203.0);
                    } else {
                        result[i] = x <= 0.5 ? x*x/3.0 : (exp((x-0.55991073)/0.17883277)+0.28466892)/12.0;
                    }
                }
                if (mode == 4u) {
                    vec3 weights = vec3(0.2126, 0.7152, 0.0722);
                    if ((flags & 8u) != 0u) weights = vec3(0.2627, 0.678, 0.0593);
                    else if ((flags & 2u) != 0u) weights = vec3(0.22897456, 0.69173852, 0.07928691);
                    float y = dot(weights, result);
                    result *= y <= 0.0 ? 0.0 : pow(y, 0.2) * 4.922419;
                }
                return result;
            }
            """, body: """
            \(coordinates)
            uint fmt = u.u0.x;
            uint flags = u.u0.y;
            vec4 a = GRADE_SAMPLE(uTex0, p);
            vec3 rgb = u.v3.w > 0.5 ? a.bgr : a.rgb;
            float alpha = a.a;
            if (fmt != 0u) {
                alpha = 1.0;
                vec4 b = GRADE_SAMPLE(uTex1, p);
                float y = a.r;
                vec2 c = b.rg;
                #if GRADE_PACKED_P010
                if (fmt >= 3u) {
                    vec2 weights = vec2(1.0, 256.0) / 257.0;
                    y = dot(a.rg, weights);
                    c = vec2(dot(b.rg, weights), dot(b.ba, weights));
                }
                #endif
                if (fmt == 1u) {
                    y = (y - 16.0/255.0) * (255.0/219.0);
                    c = (c - 128.0/255.0) * (255.0/224.0);
                } else if (fmt == 2u) {
                    c -= 128.0/255.0;
                } else if (fmt == 3u) {
                    y = (y - 4096.0/65535.0) * (65535.0/56064.0);
                    c = (c - 32768.0/65535.0) * (65535.0/57344.0);
                } else {
                    y *= 65535.0/65472.0;
                    c = (c - 32768.0/65535.0) * (65535.0/65472.0);
                }
                vec2 coeff = vec2(0.299, 0.114);
                if ((flags & 4u) != 0u) coeff = vec2(0.2627, 0.0593);
                else if ((flags & 1u) != 0u) coeff = vec2(0.2126, 0.0722);
                float r = y + 2.0 * (1.0 - coeff.x) * c.y;
                float blue = y + 2.0 * (1.0 - coeff.y) * c.x;
                rgb = vec3(r, (y - coeff.x*r - coeff.y*blue)/(1.0 - coeff.x - coeff.y), blue);
            }
            \(conversion)
            return vec4(rgb, alpha);
            """)
    }
}

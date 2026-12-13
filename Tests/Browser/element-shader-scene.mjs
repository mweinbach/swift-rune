export const width = 32, height = 16;

// One UTF-8 definition shared by two cropped placements. The GLSL path
// uses bottom-up textures while WGSL samples from a top-left origin.
const glsl = `// β
layout(std140) uniform RuneShaderBlock {
    vec2 size; vec2 pixel_size; vec2 layer_offset; vec2 layer_size;
    float scale; float time; uint param_count; uint srgb_blend;
    vec4 params[16];
} u_rune;
uniform sampler2D t_src;
layout(location=0) out vec4 rune_color;
void main() {
    vec2 tex = vec2(gl_FragCoord.x, u_rune.layer_size.y - gl_FragCoord.y);
    vec2 uv = (tex + u_rune.layer_offset) / u_rune.pixel_size;
    vec4 src = textureLod(t_src, gl_FragCoord.xy / u_rune.layer_size, 0.0);
    rune_color = vec4(u_rune.params[0].x * float(u_rune.param_count), uv.y, src.r, 1.0) * src.a;
}`;
const wgsl = `// β
struct In { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
struct Uniforms {
    size: vec2f, pixel_size: vec2f, layer_offset: vec2f, layer_size: vec2f,
    scale: f32, time: f32, param_count: u32, srgb_blend: u32, params: array<vec4f, 16>
};
@group(0) @binding(0) var t_src: texture_2d<f32>;
@group(0) @binding(1) var s_src: sampler;
@group(0) @binding(2) var<uniform> u_rune: Uniforms;
@vertex fn rune_vs_main(@builtin(vertex_index) vi: u32) -> In {
    let p = vec2f(f32((vi << 1u) & 2u), f32(vi & 2u));
    let origin = vec2f(p.x, 1.0 - p.y) * u_rune.layer_size + u_rune.layer_offset;
    return In(vec4f(p * 2.0 - 1.0, 0, 1), origin / u_rune.pixel_size);
}
@fragment fn shade(input: In) -> @location(0) vec4f {
    let src = textureSampleLevel(t_src, s_src, input.pos.xy / u_rune.layer_size, 0.0);
    return vec4f(u_rune.params[0].x * f32(u_rune.param_count), input.uv.y, src.r, 1.0) * src.a;
}`;

export function shaderScene({cached = false, wgslSource = wgsl, glslSource = glsl, extended = false} = {}) {
    const primitives = [];
    function primitive(rect, kind, tag) {
        const p = new Float32Array(32);
        p.set(rect);
        p[11] = 1;
        p[17] = kind;
        p[19] = tag;
        p.set([0, 0, width, height], 24);
        primitives.push(p);
        return p;
    }
    if (cached) {
        const parent = primitive([0, 0, width, height], 8, 1);
        parent[4] = 3;
        parent[20] = 5;
    }
    for (const x of [4, 20]) {
        const rect = [x, 2, 8, 12];
        primitive(rect, 8, 2);
        primitive(rect, 0, 1)[8] = 1;
        primitive([], 9, 0);
    }
    if (cached) primitive([], 9, 0);
    const strings = ['shade', wgslSource, glslSource].map(text => new TextEncoder().encode(text));
    const pad = count => Math.ceil(count / 4) * 4;
    const header = 56 + 128 * primitives.length;
    const uniforms = header + 28 + strings.reduce((n, s) => n + pad(s.length), 0);
    const stride = extended ? 131 : 78;
    const bytes = new Uint8Array(uniforms + stride * 8 + (extended ? 17 : 5));
    new Uint32Array(bytes.buffer, 0, 14).set([0x32475352, width, height, 1031 | (extended ? 8192 : 0), primitives.length,
        1, 1, extended ? 4 : 1, 1, 0, 0, 0, 0x3f800000]);
    primitives.forEach((p, i) => new Float32Array(bytes.buffer, 56 + 128 * i, 32).set(p));
    new Uint32Array(bytes.buffer, header, 7).set([1, 2, extended ? 0x12345679 : 0x12345678, 0x890abcde, ...strings.map(s => s.length)]);
    let offset = header + 28;
    for (const s of strings) { bytes.set(s, offset); offset += pad(s.length); }
    for (const i of [0, 1]) {
        const words = new Uint32Array(bytes.buffer, offset, stride);
        words[0] = 3 * i + Number(cached);
        const floats = new Float32Array(bytes.buffer, offset + 8, extended ? 124 : 76);
        floats.set([4, 6, 8, 12, -4 - i * 16, -2, 1, 1, 2, 4]);
        words[12] = words[13] = 1;
        floats[12] = 0.25 + i * 0.5;
        if (extended) {
            words[126] = 1;
            for (let slot = 0; slot < 4; ++slot) {
                const base = 76 + slot * 12;
                floats.set([slot, 0, 1, 1, 0, 0, 8, 12, 1, 1], base);
                words[base + 12] = 4;
                words[127 + slot] = (i && slot === 3) ? 0xffffffff : 0;
            }
        }
        offset += stride * 4;
    }
    bytes.set(extended ? [1, 255,0,0,255, 0,255,0,255, 0,0,255,255, 255,255,255,255]
        : [1, 2, 3, 4, 5], offset);
    return {bytes, header, uniforms};
}

// Independent fragment declarations check the wire layout and four sampler
// bindings without relying on the Swift shader source translator.
export function textureScene() {
    const glslSource = `
struct Slot { vec4 atlas_uv; vec4 place_rect; vec2 size; uint flags; uint reserved; };
layout(std140) uniform RuneShaderBlock { vec4 head[19]; Slot tex[4]; } u_rune;
uniform sampler2D t_tex0; uniform sampler2D t_tex1;
uniform sampler2D t_tex2; uniform sampler2D t_tex3;
layout(location=0) out vec4 rune_color;
vec3 tap(sampler2D t, Slot s) {
    if (s.flags != 4u || s.size.x < 1.) return vec3(0.);
    return texelFetch(t, ivec2(s.atlas_uv.xy), 0).rgb;
}
void main() {
    vec3 x = tap(t_tex0,u_rune.tex[0]) + 2. * tap(t_tex1,u_rune.tex[1])
        + 3. * tap(t_tex2,u_rune.tex[2]) + 4. * tap(t_tex3,u_rune.tex[3]);
    rune_color = vec4(0.1 * x, 1.);
}`;
    const wgslSource = `
struct Slot { atlas_uv: vec4f, place_rect: vec4f, size: vec2f, flags: u32, reserved: u32 };
struct Uniforms { head: array<vec4f, 19>, tex: array<Slot, 4> };
@group(0) @binding(2) var<uniform> u_rune: Uniforms;
@group(0) @binding(3) var t_tex0: texture_2d<f32>;
@group(0) @binding(4) var t_tex1: texture_2d<f32>;
@group(0) @binding(5) var t_tex2: texture_2d<f32>;
@group(0) @binding(6) var t_tex3: texture_2d<f32>;
@vertex fn rune_vs_main(@builtin(vertex_index) vi: u32) -> @builtin(position) vec4f {
    let p = vec2f(f32((vi << 1u) & 2u), f32(vi & 2u));
    return vec4f(p * 2.0 - 1.0, 0, 1);
}
fn tap(t: texture_2d<f32>, s: Slot) -> vec3f {
    if (s.flags != 4u || s.size.x < 1.) { return vec3f(0.); }
    return textureLoad(t, vec2i(s.atlas_uv.xy), 0).rgb;
}
@fragment fn shade() -> @location(0) vec4f {
    let x = tap(t_tex0,u_rune.tex[0]) + 2. * tap(t_tex1,u_rune.tex[1])
        + 3. * tap(t_tex2,u_rune.tex[2]) + 4. * tap(t_tex3,u_rune.tex[3]);
    return vec4f(0.1 * x, 1.);
}`;
    return shaderScene({extended: true, glslSource, wgslSource});
}

// Load the same prelude strings Swift prepends to user fragments. This
// supplements the independent wire-layout scene above with a real sample.
export async function transferScene() {
    async function prelude(file, variable) {
        const response = await fetch('/__rune/ElementShader' + file + '.swift');
        const source = await response.text();
        const start = source.indexOf('public let elementShaderPrelude' + variable);
        const open = source.indexOf('#"""', start), close = source.indexOf('"""#', open);
        if (start < 0 || open < 0 || close < 0) throw Error('Missing Swift ' + variable + ' prelude');
        return source.slice(open + 4, close);
    }
    const glslSource = await prelude('GLSL', 'GLSL') + `
void main() { rune_color = rune_tex0(vec2(0.5)); }`;
    const wgslSource = await prelude('MSL', 'WGSL') + `
@fragment fn shade(input: RuneShaderIn) -> @location(0) vec4f {
    return rune_tex0(vec2f(0.5));
}`;
    const {bytes, header, uniforms} = shaderScene({extended: true, glslSource, wgslSource});
    new DataView(bytes.buffer).setUint32(header + 8, 0x1234567a, true);
    // Same bytes on the same page, tagged first as sRGB then as linear.
    // Average the two taps in sRGB space after converting each separately.
    bytes.set([32, 80, 160, 255, 192, 128, 60, 255], bytes.length - 16);
    for (const i of [0, 1]) {
        const buffer = uniforms + i * 131 * 4;
        const floats = new Float32Array(bytes.buffer, buffer + 8, 124);
        floats[76 + 2] = 2;
        floats[76 + 8] = 2;
        new Uint32Array(bytes.buffer, buffer + 8, 124)[76 + 10] = i * 16;
    }
    return bytes;
}

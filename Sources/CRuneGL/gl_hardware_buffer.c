#if defined(__ANDROID__)
#include "gl_surface.h"

#include <EGL/egl.h>
#include <android/hardware_buffer.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

_Static_assert(sizeof(RuneHardwareBufferDesc) == sizeof(AHardwareBuffer_Desc), "AHardwareBuffer descriptor size");
_Static_assert(offsetof(RuneHardwareBufferDesc, rfu1) == offsetof(AHardwareBuffer_Desc, rfu1), "AHardwareBuffer descriptor alignment");

static pthread_once_t ndk_once = PTHREAD_ONCE_INIT;
static void (*retain_buffer)(AHardwareBuffer *);
static void (*release_buffer)(AHardwareBuffer *);
static int (*get_id)(const AHardwareBuffer *, uint64_t *);
static void (*describe_buffer)(const AHardwareBuffer *, AHardwareBuffer_Desc *);

static void load_ndk(void) {
    void *lib = dlopen("libandroid.so", RTLD_NOW | RTLD_LOCAL);
    if (!lib) return;
    retain_buffer = (void (*)(AHardwareBuffer *))dlsym(lib, "AHardwareBuffer_acquire");
    release_buffer = (void (*)(AHardwareBuffer *))dlsym(lib, "AHardwareBuffer_release");
    get_id = (int (*)(const AHardwareBuffer *, uint64_t *))dlsym(lib, "AHardwareBuffer_getId");
    describe_buffer = (void (*)(const AHardwareBuffer *, AHardwareBuffer_Desc *))dlsym(lib, "AHardwareBuffer_describe");
}

int rune_gl_hardware_buffer_ref(void *raw, int take_ownership, RuneHardwareBufferDesc *out) {
    pthread_once(&ndk_once, load_ndk);
    if (!raw || !out || !retain_buffer || !release_buffer || !describe_buffer) return 0;
    if (!take_ownership) retain_buffer(raw);
    AHardwareBuffer_Desc desc = {0};
    describe_buffer(raw, &desc);
    memcpy(out, &desc, sizeof(desc));
    return 1;
}

void rune_gl_hardware_buffer_release(void *buffer) {
    if (buffer && release_buffer) release_buffer(buffer);
}

int rune_gl_hardware_buffer_id(void *buffer, uint64_t *id) {
    return buffer && id && get_id && get_id(buffer, id) == 0;
}

static int gl_has(const RuneGLAPI *gl, const char *name) {
    GLint total = 0;
    gl->GetIntegerv(GL_NUM_EXTENSIONS, &total);
    for (GLint i = 0; i < total; i++) {
        const char *s = (const char *)gl->GetStringi(GL_EXTENSIONS, (GLuint)i);
        if (s && strcmp(s, name) == 0) return 1;
    }
    return 0;
}

int rune_gl_hardware_buffer_capabilities(RuneGL *renderer) {
    pthread_once(&ndk_once, load_ndk);
    const RuneGLAPI *gl = rune_gl_current_api(renderer);
    EGLDisplay dpy = eglGetCurrentDisplay();
    if (!gl || dpy == EGL_NO_DISPLAY || !retain_buffer || !release_buffer || !describe_buffer) return 0;
    const char *ext = eglQueryString(dpy, EGL_EXTENSIONS);
    if (!ext || !strstr(ext, "EGL_ANDROID_image_native_buffer") ||
        !eglGetProcAddress("eglGetNativeClientBufferANDROID") ||
        !eglGetProcAddress("glEGLImageTargetTexture2DOES")) return 0;
    int caps = 1;
    if (strstr(ext, "EGL_ANDROID_native_fence_sync") && strstr(ext, "EGL_KHR_wait_sync")) caps |= 2;
    if (gl_has(gl, "GL_OES_EGL_image_external_essl3") || gl_has(gl, "GL_EXT_YUV_target")) caps |= 4;
    return caps;
}

#define RUNE_GL_EXTERNAL_OES 0x8D65
#define RUNE_GL_RGB10_A2 0x8059
#define RUNE_GL_UNSIGNED_INT_2_10_10_10_REV 0x8368

struct RuneGLAHBBlit {
    GLuint fbo, vao, external_program, yuv_program;
    int can_read_yuv;
};

static const char *vertex =
    "#version 300 es\n"
    "precision highp float;\n"
    "out vec2 uv;\n"
    "void main() {\n"
    "  uv = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));\n"
    "  gl_Position = vec4(uv * 2.0 - 1.0, 0.0, 1.0);\n"
    "}\n";

static const char *external_fragment =
    "#version 300 es\n"
    "#extension GL_OES_EGL_image_external_essl3 : require\n"
    "precision highp float;\n"
    "uniform highp samplerExternalOES image;\n"
    "in vec2 uv;\n"
    "out vec4 rgba;\n"
    "void main() { rgba = vec4(texture(image, uv).rgb, 1.0); }\n";

/* GL_EXT_YUV_target gives the original samples. Apply matrix and range
 * here and leave transfer, primaries and tone mapping to the main pass. */
static const char *yuv_fragment =
    "#version 300 es\n"
    "#extension GL_EXT_YUV_target : require\n"
    "precision highp float;\n"
    "uniform highp __samplerExternal2DY2YEXT image;\n"
    "uniform vec4 offsets;\n"
    "uniform vec2 coefficients;\n"
    "in vec2 uv;\n"
    "out vec4 rgba;\n"
    "void main() {\n"
    "  vec3 c = texture(image, uv).xyz;\n"
    "  float y = (c.x - offsets.x) * offsets.y;\n"
    "  vec2 uv2 = (c.yz - offsets.zz) * offsets.w;\n"
    "  vec2 rb = y + 2.0 * (vec2(1.0) - coefficients) * uv2.yx;\n"
    "  float g = (y - dot(coefficients, rb)) / (1.0 - coefficients.x - coefficients.y);\n"
    "  rgba = vec4(rb.x, g, rb.y, 1.0);\n"
    "}\n";

static GLuint compile_shader(const RuneGLAPI *gl, GLenum kind, const char *source) {
    GLuint shader = gl->CreateShader(kind);
    if (!shader) return 0;
    gl->ShaderSource(shader, 1, &source, NULL);
    gl->CompileShader(shader);
    GLint ok = 0;
    gl->GetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    if (ok) return shader;
    gl->DeleteShader(shader);
    return 0;
}

static GLuint make_program(const RuneGLAPI *gl, const char *fragment) {
    GLuint vs = compile_shader(gl, GL_VERTEX_SHADER, vertex);
    GLuint fs = compile_shader(gl, GL_FRAGMENT_SHADER, fragment);
    GLuint program = vs && fs ? gl->CreateProgram() : 0;
    if (program) {
        gl->AttachShader(program, vs);
        gl->AttachShader(program, fs);
        gl->LinkProgram(program);
        /* A linked executable owns its code. Release the source modules
         * before retaining the program or extracting its binary. */
        gl->DetachShader(program, vs);
        gl->DetachShader(program, fs);
        GLint ok = 0;
        gl->GetProgramiv(program, GL_LINK_STATUS, &ok);
        if (!ok) {
            gl->DeleteProgram(program);
            program = 0;
        }
    }
    if (vs) gl->DeleteShader(vs);
    if (fs) gl->DeleteShader(fs);
    return program;
}

void rune_gl_ahb_blit_destroy(const RuneGLAPI *gl, RuneGLAHBBlit *state) {
    if (!state) return;
    if (state->external_program) gl->DeleteProgram(state->external_program);
    if (state->yuv_program) gl->DeleteProgram(state->yuv_program);
    gl->DeleteFramebuffers(1, &state->fbo);
    gl->DeleteVertexArrays(1, &state->vao);
    free(state);
}

int rune_gl_ahb_blit(const RuneGLAPI *gl, RuneGLAHBBlit **slot, void *image, GLuint texture,
                      int width, int height, const RuneGLExternalImage *source) {
    typedef void (*BindImage)(GLenum, void *);
    BindImage bind = (BindImage)eglGetProcAddress("glEGLImageTargetTexture2DOES");
    if (!bind) return 0;
    RuneGLAHBBlit *state = *slot;
    if (!state) {
        state = calloc(1, sizeof(*state));
        if (!state) return 0;
        gl->GenFramebuffers(1, &state->fbo);
        gl->GenVertexArrays(1, &state->vao);
        state->can_read_yuv = gl_has(gl, "GL_EXT_YUV_target");
        if (!state->fbo || !state->vao) {
            rune_gl_ahb_blit_destroy(gl, state);
            return 0;
        }
        *slot = state;
    }
    const int p010 = source->hardware_format == 0x36;
    const int yuv = p010 || source->hardware_format == 0x23;
    if (yuv && state->can_read_yuv && !state->yuv_program) {
        state->yuv_program = make_program(gl, yuv_fragment);
        if (!state->yuv_program) state->can_read_yuv = 0;
    }
    const int raw = yuv && state->can_read_yuv;
    if (!raw && !state->external_program)
        state->external_program = make_program(gl, external_fragment);
    const GLuint program = raw ? state->yuv_program : state->external_program;
    if (!program) return 0;

    GLint previous_draw = 0, viewport[4] = {0}, color_mask[4] = {0};
    gl->GetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &previous_draw);
    gl->GetIntegerv(0x0BA2 /* GL_VIEWPORT */, viewport);
    gl->GetIntegerv(0x0C23 /* GL_COLOR_WRITEMASK */, color_mask);
    const GLenum toggles[5] = {GL_CULL_FACE, GL_DEPTH_TEST, GL_STENCIL_TEST, GL_BLEND, GL_SCISSOR_TEST};
    GLint enabled[5] = {0};
    for (int i = 0; i < 5; i++) {
        gl->GetIntegerv(toggles[i], &enabled[i]);
        gl->Disable(toggles[i]);
    }
    gl->ColorMask(1, 1, 1, 1);
    gl->ActiveTexture(GL_TEXTURE0);
    gl->BindSampler(0, 0);
    gl->BindBuffer(GL_PIXEL_UNPACK_BUFFER, 0);
    gl->BindTexture(GL_TEXTURE_2D, texture);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    gl->TexImage2D(GL_TEXTURE_2D, 0, p010 ? RUNE_GL_RGB10_A2 : GL_RGBA8, width, height, 0, GL_RGBA,
                   p010 ? RUNE_GL_UNSIGNED_INT_2_10_10_10_REV : GL_UNSIGNED_BYTE, NULL);
    gl->BindTexture(GL_TEXTURE_2D, 0);
    gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, state->fbo);
    gl->FramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture, 0);

    int ok = 0;
    GLuint external = 0;
    gl->GenTextures(1, &external);
    if (external && gl->CheckFramebufferStatus(GL_DRAW_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE) {
        gl->BindTexture(RUNE_GL_EXTERNAL_OES, external);
        bind(RUNE_GL_EXTERNAL_OES, image);
        gl->TexParameteri(RUNE_GL_EXTERNAL_OES, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        gl->TexParameteri(RUNE_GL_EXTERNAL_OES, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        gl->TexParameteri(RUNE_GL_EXTERNAL_OES, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        gl->TexParameteri(RUNE_GL_EXTERNAL_OES, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        gl->UseProgram(program);
        gl->Uniform1i(gl->GetUniformLocation(program, "image"), 0);
        if (raw) {
            const float max = p010 ? 1023.0f : 255.0f, step = p010 ? 4.0f : 1.0f;
            const int full = source->full_range != 0;
            gl->Uniform4f(gl->GetUniformLocation(program, "offsets"),
                          full ? 0.0f : 16.0f * step / max, full ? 1.0f : max / (219.0f * step),
                          128.0f * step / max, full ? 1.0f : max / (224.0f * step));
            const uint32_t matrix = source->matrix;
            gl->Uniform2f(gl->GetUniformLocation(program, "coefficients"),
                          matrix == 0 ? 0.299f : matrix == 2 ? 0.2627f : 0.2126f,
                          matrix == 0 ? 0.114f : matrix == 2 ? 0.0593f : 0.0722f);
        }
        gl->BindVertexArray(state->vao);
        gl->Viewport(0, 0, width, height);
        gl->DrawArrays(GL_TRIANGLES, 0, 3);
        ok = gl->GetError() == GL_NO_ERROR;
    }
    gl->DeleteTextures(1, &external);
    gl->FramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, 0, 0);
    gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)previous_draw);
    gl->Viewport(viewport[0], viewport[1], viewport[2], viewport[3]);
    gl->ColorMask((GLboolean)color_mask[0], (GLboolean)color_mask[1],
                  (GLboolean)color_mask[2], (GLboolean)color_mask[3]);
    for (int i = 0; i < 5; i++) if (enabled[i]) gl->Enable(toggles[i]);
    return ok;
}
#endif

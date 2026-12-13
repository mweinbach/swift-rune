/* Direct image uploads. Never make a window context current on a worker.
 * Shared contexts are lazily allocated on the first async upload. */
#if defined(__linux__) || defined(__ANDROID__)
#include <EGL/egl.h>
#include <EGL/eglext.h>
#elif defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#endif

struct RuneGLImageWriter {
    RuneGLAPI gl;
    uint32_t formats;
    int secondary, active, maximum;
#if defined(__linux__) || defined(__ANDROID__)
    EGLDisplay display;
    EGLConfig config;
    EGLContext parent, context;
    EGLSurface surface;
    EGLenum api, saved_api;
    EGLint version;
#elif defined(_WIN32)
    HDC dc;
    HANDLE surface;
    HGLRC parent, context;
    HGLRC (WINAPI *get_current)(void);
    BOOL (WINAPI *make_current)(HDC, HGLRC);
    BOOL (WINAPI *destroy_context)(HGLRC);
    HANDLE (WINAPI *create_pbuffer)(HDC, int, int, int, const int *);
    HDC (WINAPI *get_pbuffer_dc)(HANDLE);
    BOOL (WINAPI *destroy_pbuffer)(HANDLE);
    int (WINAPI *release_pbuffer_dc)(HANDLE, HDC);
    HGLRC (WINAPI *create_context)(HDC, HGLRC, const int *);
#endif
};

static uint32_t image_compression_features(const RuneGL *r) {
    GLint count = 0, major = 0, minor = 0;
    r->gl.GetIntegerv(GL_NUM_EXTENSIONS, &count);
    r->gl.GetIntegerv(0x821B /* GL_MAJOR_VERSION */, &major);
    r->gl.GetIntegerv(0x821C /* GL_MINOR_VERSION */, &minor);
    uint32_t result = (!r->es && (major > 4 || (major == 4 && minor >= 2))) ? 1u : 0u;
    if (r->es && (major > 3 || (major == 3 && minor >= 2))) result |= 2u;
    for (GLint i = 0; i < count; ++i) {
        const char *s = (const char *)r->gl.GetStringi(GL_EXTENSIONS, (GLuint)i);
        if (!s) continue;
        if (!strcmp(s, "GL_ARB_texture_compression_bptc") || !strcmp(s, "GL_EXT_texture_compression_bptc"))
            result |= 1u;
        if (!strcmp(s, "GL_KHR_texture_compression_astc_ldr") ||
            !strcmp(s, "GL_KHR_texture_compression_astc_hdr")) result |= 2u;
    }
    return result;
}

#if defined(_WIN32)
static int capture_upload_wgl(RuneGLImageWriter *writer) {
    /* The host resolved and loaded the system module before opening the
     * current WGL context. Do not load a driver into a CPU-only process. */
    HMODULE gl = GetModuleHandleW(L"opengl32.dll");
    if (!gl) return 0;
    PROC (WINAPI *get_proc)(LPCSTR);
    HDC (WINAPI *get_dc)(void);
    BOOL (WINAPI *choose_format)(HDC, const int *, const FLOAT *, UINT, int *, UINT *);
#define UPLOAD_WGL_PROC(dst, symbol, fn) do { \
    PROC p = (PROC)fn; \
    if (!p || (uintptr_t)p <= 3 || (uintptr_t)p == UINTPTR_MAX) return 0; \
    memcpy(&(dst), &p, sizeof(p)); \
} while (0)
    UPLOAD_WGL_PROC(get_proc, wglGetProcAddress, GetProcAddress(gl, "wglGetProcAddress"));
    UPLOAD_WGL_PROC(get_dc, wglGetCurrentDC, GetProcAddress(gl, "wglGetCurrentDC"));
    UPLOAD_WGL_PROC(writer->get_current, wglGetCurrentContext, GetProcAddress(gl, "wglGetCurrentContext"));
    UPLOAD_WGL_PROC(writer->make_current, wglMakeCurrent, GetProcAddress(gl, "wglMakeCurrent"));
    UPLOAD_WGL_PROC(writer->destroy_context, wglDeleteContext, GetProcAddress(gl, "wglDeleteContext"));
    writer->parent = writer->get_current();
    HDC parent_dc = get_dc();
    if (!parent_dc || !writer->parent) return 0;
    UPLOAD_WGL_PROC(choose_format, wglChoosePixelFormatARB, get_proc("wglChoosePixelFormatARB"));
    UPLOAD_WGL_PROC(writer->create_context, wglCreateContextAttribsARB, get_proc("wglCreateContextAttribsARB"));
    UPLOAD_WGL_PROC(writer->create_pbuffer, wglCreatePbufferARB, get_proc("wglCreatePbufferARB"));
    UPLOAD_WGL_PROC(writer->get_pbuffer_dc, wglGetPbufferDCARB, get_proc("wglGetPbufferDCARB"));
    UPLOAD_WGL_PROC(writer->release_pbuffer_dc, wglReleasePbufferDCARB, get_proc("wglReleasePbufferDCARB"));
    UPLOAD_WGL_PROC(writer->destroy_pbuffer, wglDestroyPbufferARB, get_proc("wglDestroyPbufferARB"));
#undef UPLOAD_WGL_PROC
    /* WGL_DRAW_TO_PBUFFER_ARB, WGL_SUPPORT_OPENGL_ARB, WGL_PIXEL_TYPE_ARB / RGBA */
    const int attrs[] = {0x202D, 1, 0x2010, 1, 0x2013, 0x202B, 0};
    int format = 0;
    UINT count = 0;
    if (!choose_format(parent_dc, attrs, NULL, 1, &format, &count) || !count) return 0;
    writer->surface = writer->create_pbuffer(parent_dc, format, 1, 1, NULL);
    if (!writer->surface) return 0;
    writer->dc = writer->get_pbuffer_dc(writer->surface);
    return writer->dc != NULL;
}
#endif

RuneGLImageWriter *rune_gl_image_writer_create(const RuneGL *r, int secondary) {
    if (!r) return NULL;
    RuneGLImageWriter *writer = calloc(1, sizeof(*writer));
    if (!writer) return NULL;
    writer->gl = r->gl;
    writer->gl.frame_stats = NULL;
    writer->formats = image_compression_features(r);
    writer->gl.GetIntegerv(GL_MAX_TEXTURE_SIZE, &writer->maximum);
    if (!secondary) return writer;
    writer->secondary = 1;
#if defined(__linux__) || defined(__ANDROID__)
    writer->display = eglGetCurrentDisplay();
    writer->parent = eglGetCurrentContext();
    writer->api = eglQueryAPI();
    EGLint id = 0, count = 0;
    if (writer->display != EGL_NO_DISPLAY && writer->parent != EGL_NO_CONTEXT &&
        eglQueryContext(writer->display, writer->parent, EGL_CONFIG_ID, &id) &&
        eglQueryContext(writer->display, writer->parent, EGL_CONTEXT_CLIENT_VERSION, &writer->version)) {
        const EGLint attrs[] = {EGL_CONFIG_ID, id, EGL_NONE};
        if (eglChooseConfig(writer->display, attrs, &writer->config, 1, &count) && count == 1) return writer;
    }
#elif defined(_WIN32)
    if (capture_upload_wgl(writer)) return writer;
#endif
    rune_gl_image_writer_destroy(writer);
    return NULL;
}

void rune_gl_image_writer_destroy(RuneGLImageWriter *writer) {
    if (!writer) return;
    if (writer->active) rune_gl_image_writer_leave(writer);
#if defined(__linux__) || defined(__ANDROID__)
    if (writer->context) eglDestroyContext(writer->display, writer->context);
    if (writer->surface) eglDestroySurface(writer->display, writer->surface);
#elif defined(_WIN32)
    if (writer->context) writer->destroy_context(writer->context);
    if (writer->dc) writer->release_pbuffer_dc(writer->surface, writer->dc);
    if (writer->surface) writer->destroy_pbuffer(writer->surface);
#endif
    free(writer);
}

int rune_gl_image_writer_enter(RuneGLImageWriter *writer) {
    if (!writer || writer->active) return 0;
    if (writer->secondary) {
#if defined(__linux__) || defined(__ANDROID__)
        if (eglGetCurrentContext() != EGL_NO_CONTEXT) return 0;
        writer->saved_api = eglQueryAPI();
        if (!eglBindAPI(writer->api)) return 0;
        if (!writer->context) {
            const EGLint gles[] = {EGL_CONTEXT_CLIENT_VERSION, writer->version, EGL_NONE};
            const EGLint desktop[] = {EGL_NONE};
            writer->context = eglCreateContext(writer->display, writer->config, writer->parent,
                writer->api == EGL_OPENGL_ES_API ? gles : desktop);
            EGLint bits = 0;
            if (writer->context && eglGetConfigAttrib(writer->display, writer->config, EGL_SURFACE_TYPE, &bits)
                && (bits & EGL_PBUFFER_BIT)) {
                const EGLint attrs[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
                writer->surface = eglCreatePbufferSurface(writer->display, writer->config, attrs);
            }
        }
        if (!writer->context || !eglMakeCurrent(writer->display, writer->surface, writer->surface, writer->context)) {
            eglBindAPI(writer->saved_api);
            return 0;
        }
#elif defined(_WIN32)
        if (writer->get_current()) return 0;
        if (!writer->context) {
            /* WGL_CONTEXT_MAJOR_VERSION_ARB, MINOR_VERSION, PROFILE_MASK. */
            const int attrs[] = {0x2091, 3, 0x2092, 3, 0x9126, 1, 0};
            writer->context = writer->create_context(writer->dc, writer->parent, attrs);
        }
        if (!writer->context || !writer->make_current(writer->dc, writer->context)) return 0;
#else
        return 0;
#endif
    }
    writer->active = 1;
    return 1;
}

int rune_gl_image_writer_leave(RuneGLImageWriter *writer) {
    if (!writer || !writer->active) return 0;
    writer->active = 0;
    if (!writer->secondary) return 1;
    /* Wait only on the worker's isolated command stream. Publishing the
     * texture before this point would permit a half-written first draw. */
    writer->gl.Finish();
    int ok = writer->gl.GetError() == GL_NO_ERROR;
#if defined(__linux__) || defined(__ANDROID__)
    if (!eglMakeCurrent(writer->display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT)) ok = 0;
    if (!eglBindAPI(writer->saved_api)) ok = 0;
#elif defined(_WIN32)
    if (!writer->make_current(NULL, NULL)) ok = 0;
#endif
    return ok;
}

uint32_t rune_gl_image_compression(const RuneGLImageWriter *writer) {
    return writer ? writer->formats : 0;
}

static int valid_block_size(uint32_t format, int width, int height, size_t count, uint32_t features) {
    static const uint8_t blocks[][2] = {
        {4,4},{5,4},{5,5},{6,5},{6,6},{8,5},{8,6},{8,8},{10,5},{10,6},{10,8},{10,10},{12,10},{12,12}
    };
    int bw = 4, bh = 4;
    if ((features & 1u) && (format == 0x8E8Cu || format == 0x8E8Du)) {
        /* BPTC RGBA unorm or sRGB. */
    } else if ((features & 2u) && ((format >= 0x93B0u && format <= 0x93BDu) || (format >= 0x93D0u && format <= 0x93DDu))) {
        bw = blocks[format & 15u][0]; bh = blocks[format & 15u][1];
    } else return 0;
    return count <= INT_MAX && count == (((uint64_t)width + bw - 1) / bw) * (((uint64_t)height + bh - 1) / bh) * 16;
}

uint32_t rune_gl_image_write(RuneGLImageWriter *writer, uint32_t texture,
                             uint32_t format, int srgb, int width, int height,
                             int first_row, int rows, const uint8_t *bytes, size_t count) {
    if (!writer || !writer->active || !bytes || width < 1 || height < 1 ||
        width > writer->maximum || height > writer->maximum || rows < 1 || rows > height ||
        first_row < 0 || first_row > height - rows) return 0;
    if (format) {
        if (texture || rows != height || !valid_block_size(format, width, height, count, writer->formats)) return 0;
    } else if (count != (uint64_t)width * rows * 4) return 0;
    const RuneGLAPI *gl = &writer->gl;
    GLuint name = texture;
    if (!name) gl->GenTextures(1, &name);
    if (!name) return 0;
    gl->ActiveTexture(GL_TEXTURE1);
    gl->BindTexture(GL_TEXTURE_2D, name);
    gl->BindBuffer(GL_PIXEL_UNPACK_BUFFER, 0);
    gl->PixelStorei(GL_UNPACK_ALIGNMENT, 1);
    gl->PixelStorei(GL_UNPACK_ROW_LENGTH, 0);
    gl->PixelStorei(GL_UNPACK_SKIP_PIXELS, 0);
    gl->PixelStorei(GL_UNPACK_SKIP_ROWS, 0);
    if (!texture) {
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        if (format)
            gl->CompressedTexImage2D(GL_TEXTURE_2D, 0, format, width, height, 0, (GLsizei)count, bytes);
        else
            gl->TexImage2D(GL_TEXTURE_2D, 0, srgb ? GL_SRGB8_ALPHA8 : GL_RGBA8,
                           width, height, 0, GL_RGBA, GL_UNSIGNED_BYTE, rows == height ? bytes : NULL);
    }
    if (!format && (texture || rows != height))
        gl->TexSubImage2D(GL_TEXTURE_2D, 0, 0, first_row, width, rows, GL_RGBA, GL_UNSIGNED_BYTE, bytes);
    gl->BindTexture(GL_TEXTURE_2D, 0);
    if (gl->GetError() == GL_NO_ERROR) return name;
    if (!texture) gl->DeleteTextures(1, &name);
    return 0;
}

int rune_gl_image_write_region(RuneGLImageWriter *writer, uint32_t texture, uint32_t format,
                               int page_w, int page_h, int x, int y, int width, int height,
                               const uint8_t *bytes, size_t count) {
    if (!writer || !writer->active || !texture || !bytes ||
        width <= 0 || height <= 0 || width > page_w || height > page_h ||
        page_w > writer->maximum || page_h > writer->maximum ||
        x < 0 || y < 0 || x > page_w - width || y > page_h - height) return 0;
    if (format) {
        if (!valid_block_size(format, width, height, count, writer->formats)) return 0;
    } else if (count != (uint64_t)width * height * 4) return 0;
    const RuneGLAPI *gl = &writer->gl;
    gl->ActiveTexture(GL_TEXTURE1);
    gl->BindTexture(GL_TEXTURE_2D, texture);
    gl->BindBuffer(GL_PIXEL_UNPACK_BUFFER, 0);
    gl->PixelStorei(GL_UNPACK_ALIGNMENT, 1);
    gl->PixelStorei(GL_UNPACK_ROW_LENGTH, 0);
    gl->PixelStorei(GL_UNPACK_SKIP_PIXELS, 0);
    gl->PixelStorei(GL_UNPACK_SKIP_ROWS, 0);
    if (format)
        gl->CompressedTexSubImage2D(GL_TEXTURE_2D, 0, x, y, width, height, format, (GLsizei)count, bytes);
    else
        gl->TexSubImage2D(GL_TEXTURE_2D, 0, x, y, width, height, GL_RGBA, GL_UNSIGNED_BYTE, bytes);
    gl->BindTexture(GL_TEXTURE_2D, 0);
    return gl->GetError() == GL_NO_ERROR;
}

void rune_gl_image_delete(RuneGLImageWriter *writer, const uint32_t *textures, size_t count) {
    if (writer && writer->active && textures && count && count <= INT_MAX)
        writer->gl.DeleteTextures((GLsizei)count, textures);
}

void rune_gl_frame_image_views(RuneGL *r, const RuneGLImageView *views, size_t count) {
    if (!r || r->drawing) return;
    r->image_views = views;
    r->image_view_count = views ? count : 0;
}

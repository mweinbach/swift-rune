#ifdef _WIN32
#include "include/CRuneWin32.h"
#include "../CRuneGL/include/RuneGLEmbed.h"
#include "LazyGL.h"
#include "WGLWorker.h"
#include <stdio.h>
#include <stdlib.h>

struct RuneGLEmbedDevice {
    HGLRC context;
    int format, lost;
};

struct RuneGLEmbedSurface {
    RuneGLEmbedDevice *device;
    HWND window;
    HDC dc, previous_dc;
    HGLRC previous;
    int active;
};

RuneGLEmbedDevice *rune_gl_embed_device(int32_t kind, void *display, int32_t screen, uintptr_t window,
                                       char *error, size_t capacity) {
    (void)display;
    (void)screen;
    HWND hwnd = (HWND)window;
    if (kind != RuneEmbedWin32 || !hwnd || !IsWindow(hwnd)) return NULL;
    RuneGLEmbedDevice *d = calloc(1, sizeof(*d));
    if (!d) return NULL;
    HDC dc = GetDC(hwnd);
    HGLRC previous = rune_lazy_wglGetCurrentContext();
    HDC previous_dc = rune_lazy_wglGetCurrentDC();
    const char *failed = dc ? rune_wgl_configure(dc, &d->context, NULL) : "GetDC";
    if (!failed) {
        d->format = GetPixelFormat(dc);
        if (!rune_lazy_wglMakeCurrent(previous_dc, previous)) {
            rune_lazy_wglMakeCurrent(NULL, NULL);
            failed = "restore host GL context";
        }
    }
    if (dc) ReleaseDC(hwnd, dc);
    if (failed) {
        if (error && capacity) snprintf(error, capacity, "Could not open the embedded window: %s", failed);
        rune_gl_embed_device_release(d);
        return NULL;
    }
    return d;
}

void rune_gl_embed_device_release(RuneGLEmbedDevice *d) {
    if (!d) return;
    if (d->context) rune_lazy_wglDeleteContext(d->context);
    free(d);
}

int32_t rune_gl_embed_device_lost(const RuneGLEmbedDevice *d) { return !d || d->lost; }

int32_t rune_gl_embed_supports_alpha(const RuneGLEmbedDevice *d, uintptr_t window) {
    // SwapBuffers on a borrowed HWND doesn't present a composited alpha
    // visual. The RGBA pixel format describes only the backing framebuffer.
    (void)d;
    (void)window;
    return 0;
}

RuneGLEmbedSurface *rune_gl_embed_attach(RuneGLEmbedDevice *d, uintptr_t window, int32_t width, int32_t height,
                                        char *error, size_t capacity) {
    (void)width;
    (void)height;
    if (rune_gl_embed_device_lost(d) || !IsWindow((HWND)window)) return NULL;
    RuneGLEmbedSurface *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    s->device = d;
    s->window = (HWND)window;
    s->dc = GetDC(s->window);
    PIXELFORMATDESCRIPTOR format;
    if (s->dc && !GetPixelFormat(s->dc) && DescribePixelFormat(s->dc, d->format, sizeof(format), &format))
        SetPixelFormat(s->dc, d->format, &format);
    if (!s->dc || !d->format || GetPixelFormat(s->dc) != d->format || rune_gl_embed_begin(s) != 1) {
        if (error && capacity) snprintf(error, capacity, "The HWND does not support the selected OpenGL context");
        rune_gl_embed_detach(s);
        return NULL;
    }
    rune_gl_embed_end(s);
    return s;
}

void rune_gl_embed_resize(RuneGLEmbedSurface *s, int32_t width, int32_t height) {
    // The host owns the HWND and updates its client area before calling resize.
    (void)s;
    (void)width;
    (void)height;
}

void rune_gl_embed_detach(RuneGLEmbedSurface *s) {
    if (!s) return;
    rune_gl_embed_end(s);
    if (s->dc) ReleaseDC(s->window, s->dc);
    free(s);
}

int32_t rune_gl_embed_begin(RuneGLEmbedSurface *s) {
    if (!s || s->active || s->device->lost) return -1;
    s->previous = rune_lazy_wglGetCurrentContext();
    s->previous_dc = rune_lazy_wglGetCurrentDC();
    if (!rune_lazy_wglMakeCurrent(s->dc, s->device->context)) {
        rune_lazy_wglMakeCurrent(s->previous_dc, s->previous);
        return 0;
    }
    s->active = 1;
    return 1;
}

int32_t rune_gl_embed_present(RuneGLEmbedSurface *s) {
    if (!s || !s->active || s->device->lost) return -1;
    if (SwapBuffers(s->dc)) return 1;
    if (GetLastError() == ERROR_DEVICE_REMOVED) {
        s->device->lost = 1;
        return -1;
    }
    return 0;
}

void rune_gl_embed_end(RuneGLEmbedSurface *s) {
    if (!s || !s->active) return;
    s->active = 0;
    if (!rune_lazy_wglMakeCurrent(s->previous_dc, s->previous))
        rune_lazy_wglMakeCurrent(NULL, NULL);
}

void *rune_gl_embed_proc(const char *name) { return rune_win_gl_proc(name); }

uint32_t rune_gl_embed_dimension(void) {
    typedef void (APIENTRY *GetInteger)(GLenum, GLint *);
    GetInteger get = (GetInteger)rune_win_gl_proc("glGetIntegerv");
    GLint size = 0;
    if (get) get(GL_MAX_TEXTURE_SIZE, &size);
    return size > 0 ? (uint32_t)size : 1;
}
#endif

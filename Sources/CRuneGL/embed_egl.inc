// Shared by the Android and Linux embedding hosts. Leave the embedder's
// EGL display initialized and restore its API, context and draw/read surfaces.
#include "include/RuneGLEmbed.h"
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if defined(__ANDROID__)
#include <android/native_window.h>
#else
#include <X11/Xlib.h>
#include <wayland-egl.h>
#include <xcb/xcb.h>
#ifndef EGL_PLATFORM_XCB_EXT
#define EGL_PLATFORM_XCB_EXT 0x31DC
#define EGL_PLATFORM_XCB_SCREEN_EXT 0x31DE
#endif
#endif

struct RuneGLEmbedDevice {
    EGLDisplay display;
    EGLContext context;
    EGLConfig config;
    EGLenum api;
    int32_t kind, lost;
#if !defined(__ANDROID__)
    void *connection;
    uint32_t visual;
    PFNEGLCREATEPLATFORMWINDOWSURFACEEXTPROC create_surface;
#endif
};

struct RuneGLEmbedSurface {
    RuneGLEmbedDevice *device;
    EGLSurface surface;
    EGLDisplay previous_display;
    EGLContext previous;
    EGLSurface read, draw;
    EGLenum api;
    int active;
#if defined(__ANDROID__)
    ANativeWindow *window;
#else
    struct wl_egl_window *window;
    int interval_set;
#endif
};

static void embed_error(char *error, size_t capacity, const char *stage) {
    if (error && capacity) snprintf(error, capacity, "%s (EGL 0x%x)", stage, eglGetError());
}

#if !defined(__ANDROID__)
static uint32_t window_visual(int32_t kind, void *connection, uintptr_t window) {
    if (kind == RuneEmbedXlib) {
        XWindowAttributes attributes;
        if (XGetWindowAttributes(connection, (Window)window, &attributes))
            return (uint32_t)XVisualIDFromVisual(attributes.visual);
    } else if (kind == RuneEmbedXcb) {
        xcb_get_window_attributes_cookie_t cookie = xcb_get_window_attributes(connection, (xcb_window_t)window);
        xcb_get_window_attributes_reply_t *reply = xcb_get_window_attributes_reply(connection, cookie, NULL);
        if (reply) {
            uint32_t visual = reply->visual;
            free(reply);
            return visual;
        }
    }
    return 0;
}

static int connect_display(RuneGLEmbedDevice *d, void *connection, int32_t screen, uintptr_t window) {
    if (!connection || screen < 0) return 0;
    PFNEGLGETPLATFORMDISPLAYEXTPROC platform =
        (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
    d->create_surface = (PFNEGLCREATEPLATFORMWINDOWSURFACEEXTPROC)eglGetProcAddress("eglCreatePlatformWindowSurfaceEXT");
    d->connection = connection;
    if (!platform || !d->create_surface) return 0;
    if (d->kind == RuneEmbedXlib || d->kind == RuneEmbedXcb) {
        d->visual = window_visual(d->kind, connection, window);
        if (!d->visual) return 0;
        int xcb = d->kind == RuneEmbedXcb;
        EGLint attributes[] = {xcb ? EGL_PLATFORM_XCB_SCREEN_EXT : EGL_PLATFORM_X11_SCREEN_EXT, screen, EGL_NONE};
        d->display = platform(xcb ? EGL_PLATFORM_XCB_EXT : EGL_PLATFORM_X11_EXT, connection, attributes);
    } else if (d->kind == RuneEmbedWayland) {
        d->display = platform(EGL_PLATFORM_WAYLAND_EXT, connection, NULL);
    }
    return d->display != EGL_NO_DISPLAY;
}
#endif

static EGLConfig select_config(RuneGLEmbedDevice *d) {
    EGLint count = 0;
    const EGLint attrs[] = {
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RENDERABLE_TYPE, d->api == EGL_OPENGL_API ? EGL_OPENGL_BIT : EGL_OPENGL_ES3_BIT_KHR,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_NONE,
    };
    if (!eglChooseConfig(d->display, attrs, NULL, 0, &count) || count <= 0) return NULL;
    EGLConfig *configs = calloc((size_t)count, sizeof(*configs));
    if (!configs) return NULL;
    EGLConfig selected = NULL;
    if (eglChooseConfig(d->display, attrs, configs, count, &count)) {
        for (EGLint i = 0; i < count; ++i) {
#if !defined(__ANDROID__)
            EGLint visual;
            if (d->visual && (!eglGetConfigAttrib(d->display, configs[i], EGL_NATIVE_VISUAL_ID, &visual)
                              || d->visual != (uint32_t)visual)) continue;
#endif
            EGLint alpha;
            if (!selected) selected = configs[i];
            if (eglGetConfigAttrib(d->display, configs[i], EGL_ALPHA_SIZE, &alpha) && alpha == 8) {
                selected = configs[i];
                break;
            }
        }
    }
    free(configs);
    return selected;
}

static RuneGLEmbedDevice *embed_create_device(int32_t kind, void *display, int32_t screen, uintptr_t window,
                                               EGLenum api, void (*initialized)(EGLDisplay),
                                               char *error, size_t capacity) {
    if (!window) return NULL;
    RuneGLEmbedDevice *d = calloc(1, sizeof(*d));
    if (!d) return NULL;
    d->kind = kind;
    d->api = api;
#if defined(__ANDROID__)
    (void)display;
    (void)screen;
    if (kind == RuneEmbedAndroid) d->display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
#else
    connect_display(d, display, screen, window);
#endif
    if (!d->display || !eglInitialize(d->display, NULL, NULL)) {
        embed_error(error, capacity, "Could not initialize the host display");
        goto fail;
    }
    if (initialized) initialized(d->display);
    d->config = select_config(d);
    if (!d->config) {
        embed_error(error, capacity, api == EGL_OPENGL_API
            ? "No OpenGL configuration matches the native window visual"
            : "No ES3 configuration matches the native window visual");
        goto fail;
    }
    EGLenum previous_api = eglQueryAPI();
    const EGLint es[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
    const EGLint desktop[] = {
        EGL_CONTEXT_MAJOR_VERSION_KHR, 3, EGL_CONTEXT_MINOR_VERSION_KHR, 3,
        EGL_CONTEXT_OPENGL_PROFILE_MASK_KHR, EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT_KHR, EGL_NONE
    };
    if (eglBindAPI(api))
        d->context = eglCreateContext(d->display, d->config, EGL_NO_CONTEXT,
                                      api == EGL_OPENGL_API ? desktop : es);
    if (!d->context) embed_error(error, capacity, api == EGL_OPENGL_API
        ? "Could not create the OpenGL 3.3 context"
        : "Could not create the embedded ES3 context");
    eglBindAPI(previous_api);
    if (d->context) return d;
fail:
    free(d);
    return NULL;
}

RuneGLEmbedDevice *rune_gl_embed_device(int32_t kind, void *display, int32_t screen, uintptr_t window,
                                       char *error, size_t capacity) {
    return embed_create_device(kind, display, screen, window, EGL_OPENGL_ES_API, NULL, error, capacity);
}

void rune_gl_embed_device_release(RuneGLEmbedDevice *d) {
    if (!d) return;
    eglDestroyContext(d->display, d->context);
    // eglTerminate would invalidate unrelated contexts on the host's display.
    free(d);
}

int32_t rune_gl_embed_device_lost(const RuneGLEmbedDevice *d) { return !d || d->lost; }

int32_t rune_gl_embed_supports_alpha(const RuneGLEmbedDevice *d, uintptr_t window) {
    EGLint alpha = 0;
    if (!d || !window || !eglGetConfigAttrib(d->display, d->config, EGL_ALPHA_SIZE, &alpha) || alpha <= 0)
        return 0;
#if !defined(__ANDROID__)
    // X11 can expose an RGBA EGL framebuffer even for a 24-bit native
    // window. That window discards alpha during the swap.
    if (d->kind == RuneEmbedXlib) {
        XWindowAttributes attributes;
        return XGetWindowAttributes(d->connection, (Window)window, &attributes) && attributes.depth == 32;
    }
    if (d->kind == RuneEmbedXcb) {
        xcb_get_geometry_cookie_t cookie = xcb_get_geometry(d->connection, (xcb_window_t)window);
        xcb_get_geometry_reply_t *reply = xcb_get_geometry_reply(d->connection, cookie, NULL);
        int supported = reply && reply->depth == 32;
        free(reply);
        return supported;
    }
#endif
    return 1;
}

RuneGLEmbedSurface *rune_gl_embed_attach(RuneGLEmbedDevice *d, uintptr_t window,
                                        int32_t width, int32_t height, char *error, size_t capacity) {
    if (!window || width <= 0 || height <= 0 || rune_gl_embed_device_lost(d)) return NULL;
    RuneGLEmbedSurface *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    s->device = d;
#if defined(__ANDROID__)
    s->window = (ANativeWindow *)window;
    ANativeWindow_acquire(s->window);
    EGLint format;
    if (eglGetConfigAttrib(d->display, d->config, EGL_NATIVE_VISUAL_ID, &format)
        && ANativeWindow_setBuffersGeometry(s->window, width, height, format) == 0)
        s->surface = eglCreateWindowSurface(d->display, d->config, s->window, NULL);
#else
    void *native = NULL;
    Window xlib = (Window)window;
    xcb_window_t xcb = (xcb_window_t)window;
    if (d->kind == RuneEmbedWayland) {
        s->window = wl_egl_window_create((struct wl_surface *)window, width, height);
        native = s->window;
    } else if (window_visual(d->kind, d->connection, window) == d->visual) {
        native = d->kind == RuneEmbedXcb ? (void *)&xcb : (void *)&xlib;
    }
    if (native) s->surface = d->create_surface(d->display, d->config, native, NULL);
#endif
    if (!s->surface) {
        embed_error(error, capacity, "Cannot attach the host window to this EGL device");
        rune_gl_embed_detach(s);
        return NULL;
    }
    return s;
}

void rune_gl_embed_resize(RuneGLEmbedSurface *s, int32_t width, int32_t height) {
    if (!s || !s->window || width <= 0 || height <= 0) return;
#if defined(__ANDROID__)
    EGLint format;
    if (eglGetConfigAttrib(s->device->display, s->device->config, EGL_NATIVE_VISUAL_ID, &format))
        ANativeWindow_setBuffersGeometry(s->window, width, height, format);
#else
    wl_egl_window_resize(s->window, width, height, 0, 0);
#endif
}

void rune_gl_embed_detach(RuneGLEmbedSurface *s) {
    if (!s) return;
    if (s->active) rune_gl_embed_end(s);
    if (s->surface) eglDestroySurface(s->device->display, s->surface);
#if defined(__ANDROID__)
    if (s->window) ANativeWindow_release(s->window);
#else
    if (s->window) wl_egl_window_destroy(s->window);
#endif
    free(s);
}

static int32_t embed_missed(RuneGLEmbedDevice *d) {
    EGLint error = eglGetError();
    if (error == EGL_CONTEXT_LOST || error == EGL_BAD_CONTEXT || error == EGL_BAD_DISPLAY) {
        d->lost = 1;
        return -1;
    }
    return 0;
}

int32_t rune_gl_embed_begin(RuneGLEmbedSurface *s) {
    if (!s || s->device->lost || s->active) return -1;
    RuneGLEmbedDevice *d = s->device;
    s->api = eglQueryAPI();
    s->previous_display = eglGetCurrentDisplay();
    s->previous = eglGetCurrentContext();
    s->draw = eglGetCurrentSurface(EGL_DRAW);
    s->read = eglGetCurrentSurface(EGL_READ);
    if (!eglBindAPI(d->api) || !eglMakeCurrent(d->display, s->surface, s->surface, d->context)) {
        int32_t result = embed_missed(d);
        eglBindAPI(s->api);
        return result;
    }
#if !defined(__ANDROID__)
    // The application drives embedded frame pacing. Waiting for a hidden
    // wl_surface's frame callback here would block every other layer on
    // the same UI thread. The desktop GL worker manages its own interval.
    if (!s->interval_set && d->kind == RuneEmbedWayland && d->api == EGL_OPENGL_ES_API)
        s->interval_set = eglSwapInterval(d->display, 0);
#endif
    s->active = 1;
    return 1;
}

int32_t rune_gl_embed_present(RuneGLEmbedSurface *s) {
    if (!s || !s->active || s->device->lost) return -1;
    if (eglSwapBuffers(s->device->display, s->surface)) return 1;
    return embed_missed(s->device);
}

void rune_gl_embed_end(RuneGLEmbedSurface *s) {
    if (!s || !s->active) return;
    s->active = 0;
    if (!s->previous || s->api != s->device->api)
        eglMakeCurrent(s->device->display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglBindAPI(s->api);
    if (s->previous)
        eglMakeCurrent(s->previous_display, s->draw, s->read, s->previous);
}

void *rune_gl_embed_proc(const char *name) {
    if (!name) return NULL;
    void *proc = (void *)eglGetProcAddress(name);
    return proc ? proc : dlsym(RTLD_DEFAULT, name);
}

uint32_t rune_gl_embed_dimension(void) {
    typedef void (*GetInteger)(unsigned int, int *);
    GetInteger get = (GetInteger)rune_gl_embed_proc("glGetIntegerv");
    int size = 0;
    if (get) get(0x0D33 /* GL_MAX_TEXTURE_SIZE */, &size);
    return size > 0 ? (uint32_t)size : 1;
}

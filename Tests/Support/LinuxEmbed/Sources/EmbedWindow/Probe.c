#include "EmbedWindow.h"
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <SDL2/SDL.h>
#include <SDL2/SDL_syswm.h>
#include <X11/Xlib-xcb.h>
#include <X11/Xutil.h>
#include <wayland-client.h>
#include <stdio.h>
#include <stdlib.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "%s:%d: %s failed (SDL: %s)\n", __FILE__, __LINE__, #condition, SDL_GetError()); \
    abort(); \
} } while (0)

struct ProbeWindow {
    SDL_Window *host;
    SDL_SysWMinfo info;
    int xcb;
};

static EGLDisplay display;
static EGLContext context;
static EGLSurface read_surface;
static EGLSurface draw_surface;

// A second display and a different API with independent read and draw surfaces
// catch accidental unbinding of the application's existing rendering context.
void probe_start(void) {
    CHECK(SDL_Init(SDL_INIT_VIDEO) == 0);
    PFNEGLGETPLATFORMDISPLAYEXTPROC platform =
        (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
    CHECK(platform);
    display = platform(EGL_PLATFORM_SURFACELESS_MESA, NULL, NULL);
    CHECK(display && eglInitialize(display, NULL, NULL));
    CHECK(eglBindAPI(EGL_OPENGL_API));
    EGLConfig config;
    EGLint count;
    EGLint filter[] = {EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT, EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_NONE};
    CHECK(eglChooseConfig(display, filter, &config, 1, &count) && count == 1);
    context = eglCreateContext(display, config, EGL_NO_CONTEXT, NULL);
    CHECK(context);
    EGLint size[] = {EGL_WIDTH, 4, EGL_HEIGHT, 4, EGL_NONE};
    read_surface = eglCreatePbufferSurface(display, config, size);
    draw_surface = eglCreatePbufferSurface(display, config, size);
    CHECK(read_surface && draw_surface);
    CHECK(eglMakeCurrent(display, draw_surface, read_surface, context));
}

void probe_check_context(void) {
    CHECK(eglQueryAPI() == EGL_OPENGL_API);
    CHECK(eglGetCurrentContext() == context);
    CHECK(eglGetCurrentDisplay() == display);
    CHECK(eglGetCurrentSurface(EGL_READ) == read_surface);
    CHECK(eglGetCurrentSurface(EGL_DRAW) == draw_surface);
}

void probe_finish(void) {
    probe_check_context();
    CHECK(eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT));
    CHECK(eglDestroySurface(display, read_surface));
    CHECK(eglDestroySurface(display, draw_surface));
    CHECK(eglDestroyContext(display, context));
    CHECK(eglTerminate(display));
    SDL_Quit();
}

ProbeWindow *probe_open(int index, int xcb) {
    ProbeWindow *p = calloc(1, sizeof(*p));
    CHECK(p);
    p->xcb = xcb;
    p->host = SDL_CreateWindow("Host window", 20 + 210 * index, 40, 128, 96, SDL_WINDOW_SHOWN);
    CHECK(p->host);
    SDL_VERSION(&p->info.version);
    CHECK(SDL_GetWindowWMInfo(p->host, &p->info));
    CHECK(p->info.subsystem == SDL_SYSWM_X11 || p->info.subsystem == SDL_SYSWM_WAYLAND);
    SDL_PumpEvents();
    return p;
}

void *probe_display(ProbeWindow *p) {
    if (p->info.subsystem == SDL_SYSWM_WAYLAND) return p->info.info.wl.display;
    Display *d = p->info.info.x11.display;
    if (p->xcb) return XGetXCBConnection(d);
    return d;
}

uintptr_t probe_window(ProbeWindow *p) {
    if (p->info.subsystem == SDL_SYSWM_WAYLAND) return (uintptr_t)p->info.info.wl.surface;
    return p->info.info.x11.window;
}

int probe_supports_alpha(ProbeWindow *p) {
    if (p->info.subsystem == SDL_SYSWM_WAYLAND) return 1;
    XWindowAttributes attributes;
    CHECK(XGetWindowAttributes(p->info.info.x11.display, p->info.info.x11.window, &attributes));
    return attributes.depth == 32;
}

void probe_check_window(ProbeWindow *p, uint32_t rgb) {
    probe_check_context();
    SDL_PumpEvents();
    if (p->info.subsystem == SDL_SYSWM_WAYLAND) {
        CHECK(wl_display_roundtrip(p->info.info.wl.display) >= 0);
        CHECK(wl_display_get_error(p->info.info.wl.display) == 0);
        return;
    }
    Display *d = p->info.info.x11.display;
    Window w = p->info.info.x11.window;
    XWindowAttributes attributes;
    CHECK(XGetWindowAttributes(d, w, &attributes) && attributes.map_state == IsViewable);
    for (int i = 0; i < 50; i++) {
        XImage *image = XGetImage(d, w, 64, 48, 1, 1, AllPlanes, ZPixmap);
        CHECK(image);
        uint32_t value = XGetPixel(image, 0, 0) & 0xffffff;
        XDestroyImage(image);
        if (value == rgb) return;
        if (i == 49) fprintf(stderr, "expected #%06x, got #%06x\n", rgb, value);
        SDL_Delay(4);
    }
    abort();
}

void probe_close(ProbeWindow *p) {
    SDL_DestroyWindow(p->host);
    free(p);
}

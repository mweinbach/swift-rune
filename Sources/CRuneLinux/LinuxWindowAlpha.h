#pragma once

#include <SDL2/SDL_syswm.h>

// SDL2's GLX picker can return a depth-24 X visual even with GL_ALPHA_SIZE=8.
// Asking SDL for a depth-32 visual alone still leaves its default GLX drawable
// on the old FBConfig. Bind a matching GLXWindow to SDL's existing core context
// so switching transparency never replaces the native window or its resources.
#if defined(SDL_VIDEO_DRIVER_X11) && defined(SDL_HINT_VIDEO_X11_WINDOW_VISUALID) && SDL_VERSION_ATLEAST(2, 24, 0) && __has_include(<GL/glx.h>)
#include <GL/glx.h>

typedef struct {
    Display *display;
    GLXWindow drawable;
    GLXContext context;
    GLXDrawable (*current)(void);
    Bool (*bind)(Display *, GLXDrawable, GLXDrawable, GLXContext);
    void (*swap)(Display *, GLXDrawable);
    void (*destroy)(Display *, GLXWindow);
} RuneAlphaDrawable;

static bool bind_alpha_drawable(const RuneAlphaDrawable *a) {
    return !a->drawable || a->current() == a->drawable ||
           a->bind(a->display, a->drawable, a->drawable, a->context);
}

static bool rebind_alpha_context(RuneAlphaDrawable *a) {
    if (!a->drawable) return true;
    GLXContext (*current)(void) = SDL_GL_GetProcAddress("glXGetCurrentContext");
    if (!current || !(a->context = current())) return false;
    return bind_alpha_drawable(a);
}

static void close_alpha_drawable(RuneAlphaDrawable *a) {
    if (!a->drawable) return;
    a->destroy(a->display, a->drawable);
    a->drawable = 0;
}

static void swap_window(SDL_Window *window, const RuneAlphaDrawable *a) {
    if (!a->drawable) SDL_GL_SwapWindow(window);
    else if (a->current() != a->drawable) SDL_SetError("The window's GLX drawable is not current");
    else a->swap(a->display, a->drawable);
}

static bool try_alpha_drawable(const char *title, int width, int height, Uint32 flags,
                               SDL_Window **window, SDL_GLContext *context, RuneAlphaDrawable *a) {
    if (SDL_strcmp(SDL_GetCurrentVideoDriver(), "x11") != 0 ||
        SDL_GetHint(SDL_HINT_VIDEO_X11_WINDOW_VISUALID) ||
        SDL_GetHintBoolean("SDL_VIDEO_X11_FORCE_EGL", SDL_FALSE) ||
        SDL_GL_LoadLibrary(NULL) < 0) return false;

    // Resolve through the same driver as SDL. EGL-only builds have no GLX dependency.
    bool ok = false;
    GLXFBConfig *(*choose)(Display *, int, const int *, int *) = SDL_GL_GetProcAddress("glXChooseFBConfig");
    XVisualInfo *(*visual)(Display *, GLXFBConfig) = SDL_GL_GetProcAddress("glXGetVisualFromFBConfig");
    GLXWindow (*create)(Display *, GLXFBConfig, Window, const int *) = SDL_GL_GetProcAddress("glXCreateWindow");
    GLXContext (*current_context)(void) = SDL_GL_GetProcAddress("glXGetCurrentContext");
    a->current = SDL_GL_GetProcAddress("glXGetCurrentDrawable");
    a->bind = SDL_GL_GetProcAddress("glXMakeContextCurrent");
    a->swap = SDL_GL_GetProcAddress("glXSwapBuffers");
    a->destroy = SDL_GL_GetProcAddress("glXDestroyWindow");
    if (!choose || !visual || !create || !current_context || !a->current || !a->bind || !a->swap || !a->destroy)
        goto done;

    // Query before CreateWindow. FBConfig pointers must be resolved again on SDL's connection.
    Display *probe = XOpenDisplay(NULL);
    if (!probe) goto done;
    int attrs[] = {
        GLX_X_RENDERABLE, True, GLX_DRAWABLE_TYPE, GLX_WINDOW_BIT, GLX_RENDER_TYPE, GLX_RGBA_BIT,
        GLX_DOUBLEBUFFER, True, GLX_RED_SIZE, 8, GLX_GREEN_SIZE, 8, GLX_BLUE_SIZE, 8,
        GLX_ALPHA_SIZE, 8, GLX_DEPTH_SIZE, 16, None
    };
    int count = 0;
    VisualID selected = 0;
    GLXFBConfig *configs = choose(probe, DefaultScreen(probe), attrs, &count);
    for (int i = 0; configs && !selected && i < count; ++i) {
        XVisualInfo *v = visual(probe, configs[i]);
        if (!v) continue;
        if (v->depth == 32 && v->class == TrueColor) selected = v->visualid;
        XFree(v);
    }
    if (configs) XFree(configs);
    XCloseDisplay(probe);
    if (!selected) goto done;

    char hint[32];
    SDL_snprintf(hint, sizeof hint, "%lu", selected);
    if (!SDL_SetHint(SDL_HINT_VIDEO_X11_WINDOW_VISUALID, hint)) goto done;
    *window = SDL_CreateWindow(title, SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED, width, height, flags);
    SDL_ResetHint(SDL_HINT_VIDEO_X11_WINDOW_VISUALID);
    if (!*window) goto done;
    SDL_SysWMinfo info = {0};
    SDL_VERSION(&info.version);
    if (!SDL_GetWindowWMInfo(*window, &info) || info.subsystem != SDL_SYSWM_X11) goto done;
    a->display = info.info.x11.display;
    XWindowAttributes actual;
    if (!XGetWindowAttributes(a->display, info.info.x11.window, &actual) ||
        XVisualIDFromVisual(actual.visual) != selected) goto done;
    *context = SDL_GL_CreateContext(*window);
    if (!*context || !(a->context = current_context())) goto done;

    configs = choose(a->display, XScreenNumberOfScreen(actual.screen), attrs, &count);
    for (int i = 0; configs && !a->drawable && i < count; ++i) {
        XVisualInfo *v = visual(a->display, configs[i]);
        if (!v) continue;
        if (v->visualid == selected)
            a->drawable = create(a->display, configs[i], info.info.x11.window, NULL);
        XFree(v);
    }
    if (configs) XFree(configs);
    ok = a->drawable && bind_alpha_drawable(a);
done:
    if (!ok) {
        if (*context) SDL_GL_DeleteContext(*context);
        close_alpha_drawable(a);
        if (*window) SDL_DestroyWindow(*window);
        *context = NULL;
        *window = NULL;
    }
    SDL_GL_UnloadLibrary();
    return ok;
}
#else
typedef struct { int unused; } RuneAlphaDrawable;
static bool bind_alpha_drawable(const RuneAlphaDrawable *a) { (void)a; return true; }
static bool rebind_alpha_context(RuneAlphaDrawable *a) { (void)a; return true; }
static void close_alpha_drawable(RuneAlphaDrawable *a) { (void)a; }
static void swap_window(SDL_Window *window, const RuneAlphaDrawable *a) { (void)a; SDL_GL_SwapWindow(window); }
static bool try_alpha_drawable(const char *title, int width, int height, Uint32 flags,
                               SDL_Window **window, SDL_GLContext *context, RuneAlphaDrawable *a) {
    (void)title; (void)width; (void)height; (void)flags; (void)window; (void)context; (void)a;
    return false;
}
#endif

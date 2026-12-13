/* SPDX-License-Identifier: MIT
 *
 * GTK3 owns the layer role, integer-sized parent buffer, focus and hit
 * region. A fractional panel uses an input-transparent subsurface for its
 * pixels, with a viewport in the parent's logical units. Keep GTK's own
 * viewport and buffer scale untouched, including during GTK opacity fades.
 */
#include <GL/glcorearb.h>
#include <wayland-egl.h>

static const struct wl_message os_preferred[] = {{"preferred_scale", "u", NULL}};
static const struct wl_message os_destroy[] = {{"destroy", "", NULL}};
static const struct wl_interface os_fractional = {
    "wp_fractional_scale_v1", 1, 1, os_destroy, 1, os_preferred
};
static const struct wl_interface *os_scale_types[] = {&os_fractional, &wl_surface_interface};
static const struct wl_message os_fractional_methods[] = {
    {"destroy", "", NULL}, {"get_fractional_scale", "no", os_scale_types}
};
static const struct wl_interface os_fractional_manager = {
    "wp_fractional_scale_manager_v1", 1, 2, os_fractional_methods, 0, NULL
};
static const struct wl_message os_viewport_methods[] = {
    {"destroy", "", NULL}, {"set_source", "ffff", NULL}, {"set_destination", "ii", NULL}
};
static const struct wl_interface os_viewport = {
    "wp_viewport", 1, 3, os_viewport_methods, 0, NULL
};
static const struct wl_interface *os_view_types[] = {&os_viewport, &wl_surface_interface};
static const struct wl_message os_viewporter_methods[] = {
    {"destroy", "", NULL}, {"get_viewport", "no", os_view_types}
};
static const struct wl_interface os_viewporter = {
    "wp_viewporter", 1, 2, os_viewporter_methods, 0, NULL
};

#define OS_GL(f) \
    f(GETINTEGERV, GetIntegerv) f(GETFLOATV, GetFloatv) f(GETBOOLEANV, GetBooleanv) \
    f(GENFRAMEBUFFERS, GenFramebuffers) f(BINDFRAMEBUFFER, BindFramebuffer) \
    f(DELETEFRAMEBUFFERS, DeleteFramebuffers) f(GENRENDERBUFFERS, GenRenderbuffers) \
    f(BINDRENDERBUFFER, BindRenderbuffer) f(DELETERENDERBUFFERS, DeleteRenderbuffers) \
    f(RENDERBUFFERSTORAGE, RenderbufferStorage) f(FRAMEBUFFERRENDERBUFFER, FramebufferRenderbuffer) \
    f(CHECKFRAMEBUFFERSTATUS, CheckFramebufferStatus) f(BLITFRAMEBUFFER, BlitFramebuffer) \
    f(DISABLE, Disable) f(ENABLE, Enable) f(ISENABLED, IsEnabled) \
    f(COLORMASK, ColorMask) f(CLEARCOLOR, ClearColor) f(CLEAR, Clear)

struct OverlayScale {
    struct wl_proxy *preferred, *viewport;
    struct wl_surface *parent, *child;
    struct wl_subsurface *subsurface;
    struct wl_egl_window *window;
    EGLDisplay display;
    EGLSurface surface;
    EGLContext context;
    uint32_t requested, active;
    int pixel_w, pixel_h, logical_w, logical_h;
    GLuint framebuffer, color;
    GLint old_draw, old_read;
    gboolean invalid, failed, bound, published, desktop;
#define OS_PROC(symbol, fn) PFNGL##symbol##PROC fn;
    OS_GL(OS_PROC)
#undef OS_PROC
};

static void overlay_scale_changed(void *data, struct wl_proxy *source, uint32_t value) {
    RuneLinuxOverlay *s = data;
    struct OverlayScale *p = s->scale;
    if (s->closing || !p || !value || source != p->preferred || p->requested == value) return;
    p->requested = value;
    rune_overlay_redraw(s);
}
static const struct {
    void (*preferred_scale)(void *, struct wl_proxy *, uint32_t);
} os_listener = {overlay_scale_changed};

static void overlay_fractional_lost(RuneLinuxOverlay *s) {
    if (s->scale) s->scale->invalid = TRUE;
}

static void overlay_scale_child_drop(struct OverlayScale *p) {
    if (p->surface) eglDestroySurface(p->display, p->surface);
    if (p->window) wl_egl_window_destroy(p->window);
    manager_drop(&p->viewport);
    if (p->subsurface) wl_subsurface_destroy(p->subsurface);
    if (p->child) wl_surface_destroy(p->child);
    p->surface = EGL_NO_SURFACE;
    p->window = NULL;
    p->subsurface = NULL;
    p->child = NULL;
    p->logical_w = p->logical_h = p->pixel_w = p->pixel_h = 0;
    p->active = 0;
    p->published = FALSE;
    if (p->context != EGL_NO_CONTEXT && eglGetCurrentContext() == p->context) {
        if (p->framebuffer) p->DeleteFramebuffers(1, &p->framebuffer);
        if (p->color) p->DeleteRenderbuffers(1, &p->color);
        p->framebuffer = p->color = 0;
    }
}

/* Unmapping destroys the parent's wl_surface. Keep no per-role proxy
 * alive across that boundary. GL deletion belongs to the area's context. */
static void overlay_scale_detach(RuneLinuxOverlay *s) {
    struct OverlayScale *p = s->scale;
    if (!p) return;
    if (p->bound) { p->invalid = TRUE; return; }
    if (p->framebuffer && p->context != eglGetCurrentContext() && gtk_widget_get_realized(s->area))
        gtk_gl_area_make_current(GTK_GL_AREA(s->area));
    overlay_scale_child_drop(p);
    manager_drop(&p->preferred);
    s->scale = NULL;
    g_free(p);
}

static void overlay_scale_attach(RuneLinuxOverlay *s) {
    if (!s->mapped || s->backend != RuneOverlayLayer || s->closing) return;
    struct OverlayGlobals *g = s->globals;
    if (!g || !g->fractional_name || !g->viewporter_name || !g->subcompositor_name ||
        !g->compositor_name || wl_display_get_error(g->wayland)) return;
    GdkWindow *window = gtk_widget_get_window(s->window);
    if (!window || !GDK_IS_WAYLAND_WINDOW(window)) return;
    struct wl_surface *parent = gdk_wayland_window_get_wl_surface(window);
    if (!parent) return;
    if (s->scale && s->scale->parent == parent && !s->scale->invalid) return;
    overlay_scale_detach(s);
    if (s->scale) return;
    if (!g->fractional_manager)
        g->fractional_manager = wl_registry_bind(g->registry, g->fractional_name, &os_fractional_manager, 1);
    if (!g->fractional_manager) return;
    struct OverlayScale *p = s->scale = g_new0(struct OverlayScale, 1);
    p->parent = parent;
    p->preferred = wl_proxy_marshal_flags(g->fractional_manager, 1, &os_fractional, 1, 0, NULL, parent);
    if (!p->preferred || wl_proxy_add_listener(p->preferred, (void (**)(void))&os_listener, s) < 0)
        overlay_scale_detach(s);
}

static gboolean overlay_scale_context(struct OverlayScale *p) {
    p->context = eglGetCurrentContext();
    p->display = eglGetCurrentDisplay();
    if (p->context == EGL_NO_CONTEXT || p->display == EGL_NO_DISPLAY) return FALSE;
    p->desktop = eglQueryAPI() == EGL_OPENGL_API;
#define OS_LOAD(symbol, fn) \
    p->fn = (PFNGL##symbol##PROC)eglGetProcAddress("gl" #fn); \
    if (!p->fn) return FALSE;
    OS_GL(OS_LOAD)
#undef OS_LOAD
    return TRUE;
}
#undef OS_GL

static gboolean overlay_scale_child(struct OverlayGlobals *g, struct OverlayScale *p, int pw, int ph) {
    if (!overlay_scale_context(p)) return FALSE;
    if (!g->viewporter) g->viewporter = wl_registry_bind(g->registry, g->viewporter_name, &os_viewporter, 1);
    if (!g->compositor)
        g->compositor = wl_registry_bind(g->registry, g->compositor_name, &wl_compositor_interface, 3);
    if (!g->subcompositor)
        g->subcompositor = wl_registry_bind(g->registry, g->subcompositor_name, &wl_subcompositor_interface, 1);
    if (!g->viewporter || !g->compositor || !g->subcompositor) return FALSE;

    /* A configless GDK context permits any matching alpha-capable surface.
     * With an ordinary context, stay on its precise EGL configuration. */
    EGLint id = 0, count = 0;
    eglQueryContext(p->display, p->context, EGL_CONFIG_ID, &id);
    EGLint attrs[] = {EGL_SURFACE_TYPE, EGL_WINDOW_BIT, EGL_RENDERABLE_TYPE,
        p->desktop ? EGL_OPENGL_BIT : EGL_OPENGL_ES2_BIT, EGL_RED_SIZE, 8,
        EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_CONFIG_ID, id > 0 ? id : EGL_DONT_CARE, EGL_NONE};
    EGLConfig config = NULL;
    if (!eglChooseConfig(p->display, attrs, &config, 1, &count) || count != 1) return FALSE;
    EGLint alpha = 0;
    if (!eglGetConfigAttrib(p->display, config, EGL_ALPHA_SIZE, &alpha) || alpha < 8) return FALSE;

    p->child = wl_compositor_create_surface(g->compositor);
    if (!p->child) return FALSE;
    p->subsurface = wl_subcompositor_get_subsurface(g->subcompositor, p->child, p->parent);
    if (!p->subsurface) return FALSE;
    wl_subsurface_set_desync(p->subsurface);
    struct wl_region *empty = wl_compositor_create_region(g->compositor);
    if (!empty) return FALSE;
    wl_surface_set_input_region(p->child, empty);
    wl_region_destroy(empty);
    wl_surface_set_buffer_scale(p->child, 1);
    p->viewport = wl_proxy_marshal_flags(g->viewporter, 1, &os_viewport, 1, 0, NULL, p->child);
    if (!p->viewport) return FALSE;
    p->window = wl_egl_window_create(p->child, pw, ph);
    if (!p->window) return FALSE;
    p->surface = eglCreateWindowSurface(p->display, config, (EGLNativeWindowType)p->window, NULL);
    return p->surface != EGL_NO_SURFACE;
}

static void overlay_scale_restore(struct OverlayScale *p) {
    p->BindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)p->old_draw);
    p->BindFramebuffer(GL_READ_FRAMEBUFFER, (GLuint)p->old_read);
    p->bound = FALSE;
}

static gboolean overlay_scale_target(struct OverlayScale *p, int w, int h, int pw, int ph) {
    p->GetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &p->old_draw);
    p->GetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &p->old_read);
    if (!p->framebuffer) p->GenFramebuffers(1, &p->framebuffer);
    if (!p->framebuffer) return FALSE;
    p->BindFramebuffer(GL_FRAMEBUFFER, p->framebuffer);
    p->bound = TRUE;
    if (pw != p->pixel_w || ph != p->pixel_h) {
        GLint maximum = 0, old = 0;
        p->GetIntegerv(GL_MAX_RENDERBUFFER_SIZE, &maximum);
        if (pw > maximum || ph > maximum) return FALSE;
        p->GetIntegerv(GL_RENDERBUFFER_BINDING, &old);
        if (!p->color) p->GenRenderbuffers(1, &p->color);
        if (!p->color) return FALSE;
        p->BindRenderbuffer(GL_RENDERBUFFER, p->color);
        p->RenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, pw, ph);
        p->FramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, p->color);
        p->BindRenderbuffer(GL_RENDERBUFFER, (GLuint)old);
        if (p->CheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) return FALSE;
        wl_egl_window_resize(p->window, pw, ph, 0, 0);
        p->pixel_w = pw; p->pixel_h = ph;
    }
    if (w != p->logical_w || h != p->logical_h) {
        wl_proxy_marshal_flags(p->viewport, 2, NULL, 1, 0, w, h);
        p->logical_w = w; p->logical_h = h;
    }
    p->active = p->requested;
    return TRUE;
}

static void overlay_scale_begin(RuneLinuxOverlay *s, int w, int h, int gtk) {
    if (s->scale && s->scale->invalid) overlay_scale_detach(s);
    overlay_scale_attach(s);
    struct OverlayScale *p = s->scale;
    if (!p || p->failed || !p->requested) return;
    if (s->fade || (uint64_t)p->requested == (uint64_t)gtk * 120 || w <= 0 || h <= 0) {
        overlay_scale_child_drop(p);
        return;
    }
    int64_t pw = MAX(1, ((int64_t)w * p->requested + 60) / 120);
    int64_t ph = MAX(1, ((int64_t)h * p->requested + 60) / 120);
    if (pw > G_MAXINT || ph > G_MAXINT ||
        (!p->child && !overlay_scale_child(s->globals, p, (int)pw, (int)ph)) ||
        !overlay_scale_target(p, w, h, (int)pw, (int)ph)) {
        if (p->bound) overlay_scale_restore(p);
        overlay_scale_child_drop(p);
        p->failed = TRUE;
    }
}

uint32_t rune_overlay_fractional_scale(RuneLinuxOverlay *s) {
    return s && s->scale ? s->scale->active : 0;
}

/* The renderer and readbacks target a persistent GL framebuffer, just
 * like GtkGLArea. Swap only submitted frames. Bind GDK's original EGL
 * surfaces again before returning, including on a failed submission. */
int rune_overlay_present(RuneLinuxOverlay *s) {
    struct OverlayScale *p = s ? s->scale : NULL;
    if (!p || !p->bound) return 1;
    EGLSurface draw = eglGetCurrentSurface(EGL_DRAW), read = eglGetCurrentSurface(EGL_READ);
    if (p->invalid || !eglMakeCurrent(p->display, p->surface, p->surface, p->context)) return 0;
    if (!p->published) eglSwapInterval(p->display, 0);
    GLboolean scissor = p->IsEnabled(GL_SCISSOR_TEST);
    GLboolean srgb = p->desktop && p->IsEnabled(GL_FRAMEBUFFER_SRGB);
    if (scissor) p->Disable(GL_SCISSOR_TEST);
    if (srgb) p->Disable(GL_FRAMEBUFFER_SRGB);
    p->BindFramebuffer(GL_DRAW_FRAMEBUFFER, 0);
    p->BindFramebuffer(GL_READ_FRAMEBUFFER, p->framebuffer);
    p->BlitFramebuffer(0, 0, p->pixel_w, p->pixel_h, 0, 0, p->pixel_w, p->pixel_h,
                       GL_COLOR_BUFFER_BIT, GL_NEAREST);
    p->BindFramebuffer(GL_FRAMEBUFFER, p->framebuffer);
    if (scissor) p->Enable(GL_SCISSOR_TEST);
    if (srgb) p->Enable(GL_FRAMEBUFFER_SRGB);
    EGLBoolean presented = eglSwapBuffers(p->display, p->surface);
    EGLBoolean restored = eglMakeCurrent(p->display, draw, read, p->context);
    p->published = presented && restored;
    return p->published;
}

static void overlay_scale_end(RuneLinuxOverlay *s) {
    struct OverlayScale *p = s->scale;
    if (!p || !p->bound) return;
    overlay_scale_restore(p);
    if (p->published) {
        /* Clear the integer-sized GTK backing. An old translucent frame
         * must not be visible through the subsurface. */
        GLboolean mask[4], scissor = p->IsEnabled(GL_SCISSOR_TEST);
        GLfloat clear[4];
        p->GetBooleanv(GL_COLOR_WRITEMASK, mask);
        p->GetFloatv(GL_COLOR_CLEAR_VALUE, clear);
        if (scissor) p->Disable(GL_SCISSOR_TEST);
        p->ColorMask(1, 1, 1, 1);
        p->ClearColor(0, 0, 0, 0);
        p->Clear(GL_COLOR_BUFFER_BIT);
        p->ClearColor(clear[0], clear[1], clear[2], clear[3]);
        p->ColorMask(mask[0], mask[1], mask[2], mask[3]);
        if (scissor) p->Enable(GL_SCISSOR_TEST);
    }
    if (p->invalid) overlay_scale_detach(s);
}

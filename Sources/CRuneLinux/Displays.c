#if defined(__linux__) && !defined(__ANDROID__)
#include "CRuneLinux.h"
#include "../CSDL2/shim.h"
#include <X11/Xatom.h>
#include <X11/Xlib.h>
#if __has_include(<X11/extensions/Xrandr.h>)
#include <X11/extensions/Xrandr.h>
#endif
#include <wayland-client.h>
#include "WaylandOutputProtocol.inc"
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>

/* Obtain the WM's current work area from a short-lived connection. SDL2
 * delegates this query to the first screen on some X11 versions, which
 * misses an app bar reserved on another monitor. Xlib returns 32-bit
 * properties as an array of unsigned long even on LP64. */
static unsigned long *cardinals(Display *d, const char *key, unsigned long *count) {
    Atom atom = XInternAtom(d, key, True), type = None;
    int format = 0;
    unsigned long after = 0;
    unsigned char *bytes = NULL;
    if (atom != None &&
        XGetWindowProperty(d, DefaultRootWindow(d), atom, 0, 16384, False, XA_CARDINAL,
                           &type, &format, count, &after, &bytes) == Success &&
        type == XA_CARDINAL && format == 32 && !after && *count) {
        return (unsigned long *)bytes;
    }
    if (bytes) XFree(bytes);
    return NULL;
}

int rune_linux_x11_work_area(uint32_t *xywh) {
    if (!xywh) return 0;
    Display *d = XOpenDisplay(NULL);
    if (!d) return 0;
    unsigned long n = 0, count = 0;
    unsigned long *desktop = cardinals(d, "_NET_CURRENT_DESKTOP", &n);
    unsigned long *areas = cardinals(d, "_NET_WORKAREA", &count);
    int ok = areas && count >= 4 && !(count % 4);
    if (ok) {
        unsigned long offset = desktop && desktop[0] < count / 4 ? 4 * desktop[0] : 0;
        for (int i = 0; i < 4; ++i) xywh[i] = (uint32_t)areas[offset + i];
    }
    if (areas) XFree(areas);
    if (desktop) XFree(desktop);
    XCloseDisplay(d);
    return ok;
}

#if __has_include(<X11/extensions/Xrandr.h>)
/* Match the CRTC to SDL's physical bounds, rather than assuming XRandR
 * enumeration order. A mirrored CRTC may have several valid output IDs. */
static void attach_x11_ids(RuneLinuxDisplay *monitors, int count) {
    void *lib = dlopen("libXrandr.so.2", RTLD_NOW | RTLD_LOCAL);
    if (!lib) return;
    __typeof__(&XRRQueryVersion) version = dlsym(lib, "XRRQueryVersion");
    __typeof__(&XRRGetScreenResourcesCurrent) resources = dlsym(lib, "XRRGetScreenResourcesCurrent");
    __typeof__(&XRRFreeScreenResources) free_resources = dlsym(lib, "XRRFreeScreenResources");
    __typeof__(&XRRGetCrtcInfo) info = dlsym(lib, "XRRGetCrtcInfo");
    __typeof__(&XRRFreeCrtcInfo) free_info = dlsym(lib, "XRRFreeCrtcInfo");
    Display *d = version && resources && free_resources && info && free_info ? XOpenDisplay(NULL) : NULL;
    int major = 0, minor = 0;
    if (d && version(d, &major, &minor) && (major > 1 || (major == 1 && minor >= 3))) {
        XRRScreenResources *screen = resources(d, DefaultRootWindow(d));
        for (int i = 0; screen && i < screen->ncrtc; ++i) {
            XRRCrtcInfo *crtc = info(d, screen, screen->crtcs[i]);
            if (!crtc) continue;
            for (int j = 0; crtc->mode && j < count; ++j) {
                RuneLinuxDisplay *m = &monitors[j];
                if (m->crtc || crtc->x != m->x || crtc->y != m->y ||
                    crtc->width != m->width || crtc->height != m->height) continue;
                m->crtc = (uint32_t)screen->crtcs[i];
                if (crtc->noutput > 0) {
                    uint32_t *outputs = calloc((size_t)crtc->noutput, sizeof(*outputs));
                    if (outputs) {
                        for (int k = 0; k < crtc->noutput; ++k) outputs[k] = (uint32_t)crtc->outputs[k];
                        m->outputs = outputs;
                        m->output_count = crtc->noutput;
                    }
                }
                break;
            }
            free_info(crtc);
        }
        if (screen) free_resources(screen);
    }
    if (d) XCloseDisplay(d);
    dlclose(lib);
}
#else
static void attach_x11_ids(RuneLinuxDisplay *monitors, int count) { (void)monitors; (void)count; }
#endif

/* wl_output global names are common across clients. Probe them on a private
 * connection so discovery never dispatches pending SDL or GTK events. */
struct linux_output {
    struct linux_output *next;
    struct wl_output *proxy;
    struct wl_proxy *xdg;
    uint32_t global;
    char *name, *model;
    int32_t x, y, width, height, transform, scale;
    int32_t logical_x, logical_y, logical_width, logical_height;
    bool geometry, logical, removed, used;
};

struct output_probe {
    struct linux_output *first;
    struct wl_proxy *manager;
    uint32_t manager_name;
};

static void output_geometry(void *data, struct wl_output *proxy, int32_t x, int32_t y, int32_t w,
                            int32_t h, int32_t subpixel, const char *make, const char *model, int32_t transform) {
    (void)proxy; (void)w; (void)h; (void)subpixel; (void)make;
    struct linux_output *out = data;
    out->x = x; out->y = y;
    out->geometry = true;
    out->transform = transform;
    free(out->model);
    out->model = model && *model ? strdup(model) : NULL;
}

static void output_mode(void *data, struct wl_output *proxy, uint32_t flags, int32_t width, int32_t height, int32_t hz) {
    (void)proxy; (void)hz;
    if (!(flags & WL_OUTPUT_MODE_CURRENT)) return;
    struct linux_output *out = data;
    out->width = width; out->height = height;
}

static void output_done(void *data, struct wl_output *proxy) { (void)data; (void)proxy; }
static void output_scale(void *data, struct wl_output *proxy, int32_t scale) {
    (void)proxy;
    ((struct linux_output *)data)->scale = scale;
}
#ifdef WL_OUTPUT_NAME_SINCE_VERSION
static void output_name(void *data, struct wl_output *proxy, const char *name) {
    (void)proxy;
    struct linux_output *out = data;
    free(out->name);
    out->name = name && *name ? strdup(name) : NULL;
}
static void output_description(void *data, struct wl_output *proxy, const char *name) {
    (void)data; (void)proxy; (void)name;
}
#endif
static const struct wl_output_listener outputs = {
    .geometry = output_geometry, .mode = output_mode, .done = output_done, .scale = output_scale,
#ifdef WL_OUTPUT_NAME_SINCE_VERSION
    .name = output_name, .description = output_description,
#endif
};

static void logical_position(void *data, struct wl_proxy *proxy, int32_t x, int32_t y) {
    (void)proxy;
    struct linux_output *out = data;
    out->logical_x = x; out->logical_y = y;
    out->logical = true;
}
static void logical_size(void *data, struct wl_proxy *proxy, int32_t width, int32_t height) {
    (void)proxy;
    struct linux_output *out = data;
    out->logical_width = width; out->logical_height = height;
}
static void logical_done(void *data, struct wl_proxy *proxy) { (void)data; (void)proxy; }
static void logical_name(void *data, struct wl_proxy *proxy, const char *name) {
    (void)proxy;
    struct linux_output *out = data;
    if (!out->name && name && *name) out->name = strdup(name);
}
static void logical_description(void *data, struct wl_proxy *proxy, const char *name) {
    (void)data; (void)proxy; (void)name;
}

static void (*logical_events[])(void) = {
    (void (*)(void))logical_position, (void (*)(void))logical_size, (void (*)(void))logical_done,
    (void (*)(void))logical_name, (void (*)(void))logical_description,
};

static void add_output(void *data, struct wl_registry *registry, uint32_t id, const char *iface, uint32_t version) {
    struct output_probe *probe = data;
    if (!strcmp(iface, "zxdg_output_manager_v1") && !probe->manager) {
        probe->manager_name = id;
        probe->manager = wl_registry_bind(registry, id, &zxdg_output_manager_v1_interface, version < 3 ? version : 3);
        return;
    }
    if (strcmp(iface, "wl_output")) return;
    struct linux_output **first = &probe->first, *out = calloc(1, sizeof(*out));
    if (!out) return;
    out->global = id;
#ifdef WL_OUTPUT_NAME_SINCE_VERSION
    uint32_t max_version = 4;
#else
    uint32_t max_version = 2;
#endif
    out->proxy = wl_registry_bind(registry, id, &wl_output_interface, version < max_version ? version : max_version);
    if (!out->proxy) { free(out); return; }
    out->next = *first;
    *first = out;
    wl_output_add_listener(out->proxy, &outputs, out);
}

static void remove_output(void *data, struct wl_registry *registry, uint32_t id) {
    (void)registry;
    struct output_probe *probe = data;
    if (id == probe->manager_name) probe->manager_name = 0;
    for (struct linux_output *out = probe->first; out; out = out->next)
        if (out->global == id) out->removed = true;
}

static const struct wl_registry_listener registry_outputs = {add_output, remove_output};

static void resolve_wayland_id(RuneLinuxDisplay *m, struct linux_output *first) {
    struct linux_output *best = NULL;
    int score = 0;
    for (struct linux_output *out = first; out; out = out->next) {
        if (out->removed || out->used) continue;
        int weight = 0;
        if (out->name && m->name && !strcmp(out->name, m->name)) weight += 16;
        if (out->model && m->name && !strcmp(out->model, m->name)) weight += 4;
        if (out->logical && m->x == out->logical_x && m->y == out->logical_y) weight += 4;
        if (out->geometry && m->x == out->x && m->y == out->y) weight += 1;
        if (out->width > 0 && out->height > 0 &&
            m->width == (uint32_t)((out->transform & 1) ? out->height : out->width) &&
            m->height == (uint32_t)((out->transform & 1) ? out->width : out->height)) weight += 2;
        if (weight > score) { score = weight; best = out; }
        else if (weight == score) best = NULL;
    }
    /* Keep the SDL ordinal as a fallback rather than invent an association
     * for ambiguous mirrored or identically-named outputs. */
    if (!best || score < 2) return;
    best->used = true;
    m->wayland_global = best->global;
    m->connector = best->name ? strdup(best->name) : NULL;
    m->has_geometry = best->geometry;
    m->geometry_x = best->x; m->geometry_y = best->y;
    m->mode_width = best->width; m->mode_height = best->height;
    m->transform = best->transform; m->integer_scale = best->scale;
    m->has_logical_position = best->logical;
    m->logical_x = best->logical_x; m->logical_y = best->logical_y;
    m->logical_width = best->logical_width; m->logical_height = best->logical_height;
}

static void attach_wayland_ids(RuneLinuxDisplay *monitors, int count) {
    if (getenv("WAYLAND_SOCKET")) return; /* never take over an inherited fd */
    struct wl_display *d = wl_display_connect(NULL);
    if (!d) return;
    struct wl_registry *registry = wl_display_get_registry(d);
    struct output_probe probe = {0};
    if (registry && wl_registry_add_listener(registry, &registry_outputs, &probe) == 0 && wl_display_roundtrip(d) >= 0) {
        /* The manager can come after the outputs in registry order. Bind
         * it first, then collect position, transform and mode together. */
        if (probe.manager && probe.manager_name) {
            for (struct linux_output *out = probe.first; out; out = out->next) {
                if (out->removed) continue;
                out->xdg = wl_proxy_marshal_constructor_versioned(probe.manager, 1, &zxdg_output_v1_interface,
                                                                   wl_proxy_get_version(probe.manager), NULL, out->proxy);
                if (out->xdg) wl_proxy_add_listener(out->xdg, logical_events, out);
            }
        }
        if (wl_display_roundtrip(d) >= 0) {
            for (int i = 0; i < count; ++i) resolve_wayland_id(&monitors[i], probe.first);
        }
    }
    while (probe.first) {
        struct linux_output *out = probe.first;
        probe.first = out->next;
        if (out->xdg) wl_proxy_destroy(out->xdg);
        wl_output_destroy(out->proxy);
        free(out->name);
        free(out->model);
        free(out);
    }
    if (probe.manager) wl_proxy_destroy(probe.manager);
    if (registry) wl_registry_destroy(registry);
    wl_display_disconnect(d);
}

int rune_linux_native_displays(void *context, RuneLinuxNativeDisplayVisitor visit) {
    if (!visit || SDL_InitSubSystem(SDL_INIT_VIDEO) < 0) return -1;
    const char *driver = SDL_GetCurrentVideoDriver();
    bool wayland = driver && !strcmp(driver, "wayland"), x11 = driver && !strcmp(driver, "x11");
    int count = SDL_GetNumVideoDisplays(), n = 0;
    RuneLinuxDisplay *displays = count > 0 ? calloc((size_t)count, sizeof(*displays)) : NULL;
    if (count > 0 && !displays) count = -1;
    for (int i = 0; i < count; i++) {
        SDL_Rect bounds;
        SDL_DisplayMode mode;
        if (SDL_GetDisplayBounds(i, &bounds) < 0 || SDL_GetCurrentDisplayMode(i, &mode) < 0 ||
            bounds.w <= 0 || bounds.h <= 0 || mode.w <= 0 || mode.h <= 0) continue;
        double scale = (double)mode.w / bounds.w;
        /* Wayland origins already live in compositor logical space. Only
         * the dimensions are expressed in physical pixels. */
        displays[n++] = (RuneLinuxDisplay){
            .index = (uint32_t)i, .name = SDL_GetDisplayName(i),
            .x = bounds.x, .y = bounds.y, .width = (uint32_t)mode.w, .height = (uint32_t)mode.h,
            .scale = scale, .primary = i == 0
        };
    }
    if (n && x11) attach_x11_ids(displays, n);
    if (n && wayland) attach_wayland_ids(displays, n);
    for (int i = 0; i < n; ++i) {
        visit(context, &displays[i]);
        free((void *)displays[i].outputs);
        free((void *)displays[i].connector);
    }
    free(displays);
    SDL_QuitSubSystem(SDL_INIT_VIDEO);
    return count;
}

typedef struct { void *context; RuneLinuxDisplayVisitor visit; } DisplayVisitor;
static void visit_display(void *data, const RuneLinuxDisplay *d) {
    DisplayVisitor *v = data;
    v->visit(v->context, d->index, d->name, d->x, d->y, d->width, d->height, d->scale, d->primary);
}
int rune_linux_displays(void *context, RuneLinuxDisplayVisitor visit) {
    DisplayVisitor v = { context, visit };
    return visit ? rune_linux_native_displays(&v, visit_display) : -1;
}
#endif

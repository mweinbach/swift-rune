#if defined(__linux__) && !defined(__ANDROID__)
#define _GNU_SOURCE
#include "CRuneLinux.h"
#include "../CSDL2/shim.h"
#include <SDL2/SDL_syswm.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>

/* SDL owns the window's wl_surface listener. Mirror its output membership
 * without replacing the listener or looking through SDL's private structures.
 * Only geometry observers create this subsurface. It has an empty input
 * region and a single transparent pixel over the real drawable. The
 * compositor may immediately evict an occluded surface from every output. */
static const struct wl_message viewport_methods[] = {
    {"destroy", "", NULL}, {"set_source", "ffff", NULL}, {"set_destination", "ii", NULL}
};
static const struct wl_interface viewport_type = {"wp_viewport", 1, 3, viewport_methods, 0, NULL};
static const struct wl_interface *viewport_args[] = {&viewport_type, &wl_surface_interface};
static const struct wl_message viewporter_methods[] = {
    {"destroy", "", NULL}, {"get_viewport", "no", viewport_args}
};
static const struct wl_interface viewporter_type = {"wp_viewporter", 1, 2, viewporter_methods, 0, NULL};

struct Output {
    struct wl_output *object;
    uint32_t name;
    bool entered;
    struct Output *next;
};

struct RuneWaylandGeometry {
    uint32_t id, wake;
    struct wl_display *display;
    struct wl_registry *registry;
    struct wl_callback *ready;
    struct wl_compositor *compositor;
    struct wl_subcompositor *subcompositor;
    struct wl_shm *shm;
    struct wl_surface *parent, *probe;
    struct wl_subsurface *subsurface;
    struct wl_proxy *viewporter, *viewport;
    struct wl_buffer *pixel;
    struct Output *outputs;
    int width, height, has_output;
    bool changed, pending;
};

static void set_state(RuneWaylandGeometry *g, int state) {
    if (state == g->has_output) return;
    g->has_output = state;
    if (!g->changed) rune_linux_wake(g->id, g->wake);
    g->changed = true;
}

static void sample(RuneWaylandGeometry *g) {
    if (!g->subsurface) return;
    for (struct Output *o = g->outputs; o; o = o->next) {
        if (o->entered) { set_state(g, 1); return; }
    }
    set_state(g, 0);
}

static void membership(RuneWaylandGeometry *g, struct wl_output *output, bool entered) {
    for (struct Output *o = g->outputs; o; o = o->next) {
        // Output events may also reference a binding owned by SDL or a sibling.
        if (o->object != output || o->entered == entered) continue;
        o->entered = entered;
        sample(g);
        return;
    }
}

static void enter(void *data, struct wl_surface *surface, struct wl_output *output) {
    (void)surface;
    membership(data, output, true);
}

static void leave(void *data, struct wl_surface *surface, struct wl_output *output) {
    (void)surface;
    membership(data, output, false);
}

static const struct wl_surface_listener surface_events = {.enter = enter, .leave = leave};

static void release_output(struct Output *o) {
    if (wl_output_get_version(o->object) >= WL_OUTPUT_RELEASE_SINCE_VERSION) wl_output_release(o->object);
    else wl_output_destroy(o->object);
    free(o);
}

static void global(void *data, struct wl_registry *registry, uint32_t name,
                   const char *type, uint32_t version) {
    RuneWaylandGeometry *g = data;
    if (!strcmp(type, "wl_output")) {
        for (struct Output *o = g->outputs; o; o = o->next) if (o->name == name) return;
        struct Output *o = calloc(1, sizeof(*o));
        if (!o) return;
        o->name = name;
        o->object = wl_registry_bind(registry, name, &wl_output_interface, version >= 3 ? 3 : 1);
        if (!o->object) { free(o); return; }
        o->next = g->outputs;
        g->outputs = o;
    } else if (!g->compositor && !strcmp(type, "wl_compositor")) {
        g->compositor = wl_registry_bind(registry, name, &wl_compositor_interface, 1);
    } else if (!g->subcompositor && !strcmp(type, "wl_subcompositor")) {
        g->subcompositor = wl_registry_bind(registry, name, &wl_subcompositor_interface, 1);
    } else if (!g->shm && !strcmp(type, "wl_shm")) {
        g->shm = wl_registry_bind(registry, name, &wl_shm_interface, 1);
    } else if (!g->viewporter && !strcmp(type, "wp_viewporter")) {
        g->viewporter = wl_registry_bind(registry, name, &viewporter_type, 1);
    }
}

static void removed(void *data, struct wl_registry *registry, uint32_t name) {
    (void)registry;
    RuneWaylandGeometry *g = data;
    struct Output **link = &g->outputs;
    while (*link) {
        struct Output *o = *link;
        if (o->name == name) {
            *link = o->next;
            release_output(o);
            // A disappearing monitor need not emit a final surface.leave.
            sample(g);
            return;
        }
        link = &o->next;
    }
}

static const struct wl_registry_listener registry_events = {.global = global, .global_remove = removed};

static struct wl_buffer *transparent_pixel(struct wl_shm *shm) {
    int fd = memfd_create("rune-output-observer", MFD_CLOEXEC);
    if (fd < 0) return NULL;
    struct wl_shm_pool *pool = ftruncate(fd, 4) == 0 ? wl_shm_create_pool(shm, fd, 4) : NULL;
    close(fd);
    if (!pool) return NULL;
    struct wl_buffer *buffer = wl_shm_pool_create_buffer(pool, 0, 1, 1, 4, WL_SHM_FORMAT_ARGB8888);
    wl_shm_pool_destroy(pool);
    return buffer;
}

static void configure(RuneWaylandGeometry *g) {
    int width = 1, height = 1;
    SDL_Window *window = SDL_GetWindowFromID(g->id);
    if (!window) return;
    SDL_GetWindowSize(window, &width, &height);
    if (width < 1 || height < 1 || (g->width == width && g->height == height)) return;
    g->width = width;
    g->height = height;
    if (g->viewport) wl_proxy_marshal(g->viewport, 2, width, height);
    else wl_subsurface_set_position(g->subsurface, width / 2, height / 2);
    wl_surface_damage(g->probe, 0, 0, width, height);
    wl_surface_commit(g->probe);
}

static bool install(RuneWaylandGeometry *g) {
    if (!g->compositor || !g->subcompositor || !g->shm) return false;
    g->pixel = transparent_pixel(g->shm);
    if (!g->pixel) return false;
    g->probe = wl_compositor_create_surface(g->compositor);
    if (!g->probe || wl_surface_add_listener(g->probe, &surface_events, g) != 0) return false;
    struct wl_region *empty = wl_compositor_create_region(g->compositor);
    if (!empty) return false;
    wl_surface_set_input_region(g->probe, empty);
    wl_region_destroy(empty);
    g->subsurface = wl_subcompositor_get_subsurface(g->subcompositor, g->probe, g->parent);
    if (!g->subsurface) return false;
    wl_subsurface_set_desync(g->subsurface);
    if (g->viewporter)
        g->viewport = wl_proxy_marshal_constructor(g->viewporter, 1, &viewport_type, NULL, g->probe);
    wl_surface_attach(g->probe, g->pixel, 0, 0);
    configure(g);
    return true;
}

static void discovered(void *data, struct wl_callback *callback, uint32_t serial) {
    (void)serial;
    RuneWaylandGeometry *g = data;
    wl_callback_destroy(callback);
    g->ready = NULL;
    if (!install(g)) {
        set_state(g, -1);
    } else {
        // A subsurface becomes part of its parent's scene at a parent commit,
        // even when the child is desynchronized. Complete that commit on the
        // host's idle turn, outside the display dispatcher and GPU submission.
        g->pending = true;
        rune_linux_wake(g->id, g->wake);
    }
    wl_display_flush(g->display);
}

static const struct wl_callback_listener discovery_events = {.done = discovered};

RuneWaylandGeometry *rune_linux_geometry_watch(RuneLinuxWindow *host) {
    if (!host || !rune_linux_is_wayland()) return NULL;
    SDL_Window *window = SDL_GetWindowFromID(rune_linux_id(host));
    SDL_SysWMinfo info = {0};
    SDL_VERSION(&info.version);
    if (!window || !SDL_GetWindowWMInfo(window, &info) || info.subsystem != SDL_SYSWM_WAYLAND ||
        !info.info.wl.display || !info.info.wl.surface) return NULL;
    RuneWaylandGeometry *g = calloc(1, sizeof(*g));
    if (!g) return NULL;
    g->id = rune_linux_id(host);
    g->wake = rune_linux_wake_type(host);
    g->display = info.info.wl.display;
    g->parent = info.info.wl.surface;
    // Let SDL dispatch our callbacks in its normal event pump. No nested
    // dispatch or display roundtrip on the launch or resize path.
    g->registry = wl_display_get_registry(g->display);
    if (!g->registry || wl_registry_add_listener(g->registry, &registry_events, g)) goto fail;
    g->ready = wl_display_sync(g->display);
    if (!g->ready || wl_callback_add_listener(g->ready, &discovery_events, g)) goto fail;
    wl_display_flush(g->display);
    return g;
fail:
    rune_linux_geometry_close(g);
    return NULL;
}

static void publish(RuneWaylandGeometry *g) {
    if (!g || !g->pending) return;
    SDL_Window *window = SDL_GetWindowFromID(g->id);
    if (!window || !(SDL_GetWindowFlags(window) & SDL_WINDOW_SHOWN)) return;
    SDL_SysWMinfo info = {0};
    SDL_VERSION(&info.version);
    if (!SDL_GetWindowWMInfo(window, &info) || info.subsystem != SDL_SYSWM_WAYLAND ||
        info.info.wl.surface != g->parent) return;
    g->pending = false;
    if (g->has_output > 0) return; // the first application frame already mapped it
    wl_surface_commit(g->parent);
    wl_display_flush(g->display);
}

int32_t rune_linux_geometry_has_output(RuneWaylandGeometry *g) {
    if (!g) return -1;
    publish(g);
    if (g->subsurface && g->has_output >= 0) configure(g);
    return g->has_output;
}

bool rune_linux_geometry_changed(RuneWaylandGeometry *g) {
    publish(g);
    if (!g || !g->changed) return false;
    g->changed = false;
    return true;
}

static void release_object(struct wl_proxy *proxy) {
    if (!proxy) return;
    wl_proxy_marshal(proxy, 0);
    wl_proxy_destroy(proxy);
}

void rune_linux_geometry_close(RuneWaylandGeometry *g) {
    if (!g) return;
    if (g->ready) wl_callback_destroy(g->ready);
    release_object(g->viewport);
    if (g->subsurface) wl_subsurface_destroy(g->subsurface);
    if (g->probe) wl_surface_destroy(g->probe);
    if (g->pixel) wl_buffer_destroy(g->pixel);
    while (g->outputs) {
        struct Output *o = g->outputs;
        g->outputs = o->next;
        release_output(o);
    }
    release_object(g->viewporter);
    if (g->shm) wl_shm_destroy(g->shm);
    if (g->subcompositor) wl_subcompositor_destroy(g->subcompositor);
    if (g->compositor) wl_compositor_destroy(g->compositor);
    if (g->registry) wl_registry_destroy(g->registry);
    free(g);
}
#endif

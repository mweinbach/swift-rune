#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneLinuxWayland.h"
#include "CRuneLinux.h"
#include "../CSDL2/shim.h"
#include <SDL2/SDL_syswm.h>
#include <stdlib.h>
#include <string.h>
#include <wayland-client.h>

// Wire ABI for ext-background-effect-v1 and KDE blur v1. Keep symbols local
// so applications can also link the generated client bindings. These opcodes
// work with libwayland versions preceding wl_proxy_marshal_flags.
static const struct wl_interface *region_arg[] = {&wl_region_interface};
static const struct wl_interface *surface_arg[] = {&wl_surface_interface};
static const struct wl_interface *uint_arg[] = {NULL};
static const struct wl_message ext_requests[] = {
    {"destroy", "", NULL}, {"set_blur_region", "?o", region_arg},
};
static const struct wl_interface ext_surface = {
    "ext_background_effect_surface_v1", 1, 2, ext_requests, 0, NULL,
};
static const struct wl_interface *ext_args[] = {&ext_surface, &wl_surface_interface};
static const struct wl_message ext_factory_requests[] = {
    {"destroy", "", NULL}, {"get_background_effect", "no", ext_args},
};
static const struct wl_message ext_events[] = {{"capabilities", "u", uint_arg}};
static const struct wl_interface ext_manager = {
    "ext_background_effect_manager_v1", 1, 2, ext_factory_requests, 1, ext_events,
};
static const struct wl_message kde_requests[] = {
    {"commit", "", NULL}, {"set_region", "?o", region_arg}, {"release", "", NULL},
};
static const struct wl_interface kde_blur = {"org_kde_kwin_blur", 1, 3, kde_requests, 0, NULL};
static const struct wl_interface *kde_args[] = {&kde_blur, &wl_surface_interface};
static const struct wl_message kde_factory_requests[] = {
    {"create", "no", kde_args}, {"unset", "o", surface_arg},
};
static const struct wl_interface kde_manager = {
    "org_kde_kwin_blur_manager", 1, 2, kde_factory_requests, 0, NULL,
};

typedef struct BackdropGlobals BackdropGlobals;
struct RuneLinuxBackdrop {
    BackdropGlobals *globals;
    RuneLinuxBackdrop *next;
    struct wl_surface *surface;
    struct wl_proxy *effect, *blur;
    uint32_t id, wake;
    void *context;
    void (*redraw)(void *);
};

struct BackdropGlobals {
    struct wl_display *display;
    uint64_t display_generation;
    struct wl_registry *registry;
    struct wl_compositor *compositor;
    struct wl_proxy *ext, *kde;
    uint32_t compositor_id, ext_id, kde_id, capabilities;
    RuneLinuxBackdrop *windows;
    bool overlay_display;
    BackdropGlobals *next;
};

// SDL dispatches the default queue on the video thread. Its display and
// surfaces are borrowed. Each display owns just one registry listener.
static _Thread_local BackdropGlobals *displays;

static bool globals_live(const BackdropGlobals *g) {
    return g && rune_linux_wayland_display_matches(g->display, g->display_generation);
}

static int32_t preferred(const BackdropGlobals *g) {
    if (!globals_live(g) || !g->compositor) return 0;
    if (g->ext) return (g->capabilities & 1u) ? 2 : 1;
    return g->kde ? 3 : 0;
}

static void changed(BackdropGlobals *g, int32_t previous) {
    if (preferred(g) == previous) return;
    for (RuneLinuxBackdrop *b = g->windows; b; b = b->next) {
        if (b->redraw) b->redraw(b->context);
        else rune_linux_wake(b->id, b->wake);
    }
}

static void capabilities(void *data, struct wl_proxy *manager, uint32_t flags) {
    BackdropGlobals *g = data;
    if (manager != g->ext) return;
    int32_t previous = preferred(g);
    g->capabilities = flags;
    changed(g, previous);
}

static void destroy_ext_manager(BackdropGlobals *g) {
    if (!g->ext) return;
    if (!wl_display_get_error(g->display)) wl_proxy_marshal(g->ext, 0);
    wl_proxy_destroy(g->ext);
    g->ext = NULL;
    g->capabilities = 0;
}

static void registry_global(void *data, struct wl_registry *registry, uint32_t name,
                            const char *interface, uint32_t version) {
    if (!version) return;
    BackdropGlobals *g = data;
    int32_t previous = preferred(g);
    if (!g->compositor && strcmp(interface, wl_compositor_interface.name) == 0) {
        g->compositor_id = name;
        g->compositor = wl_registry_bind(registry, name, &wl_compositor_interface, 1);
    } else if (!g->ext && strcmp(interface, ext_manager.name) == 0) {
        g->ext_id = name;
        g->ext = wl_registry_bind(registry, name, &ext_manager, 1);
        static void (*listener[])(void) = {(void (*)(void))capabilities};
        if (g->ext && wl_proxy_add_listener(g->ext, listener, g)) destroy_ext_manager(g);
    } else if (!g->kde && strcmp(interface, kde_manager.name) == 0) {
        g->kde_id = name;
        g->kde = wl_registry_bind(registry, name, &kde_manager, 1);
    }
    changed(g, previous);
}

static void registry_removed(void *data, struct wl_registry *registry, uint32_t name) {
    (void)registry;
    BackdropGlobals *g = data;
    int32_t previous = preferred(g);
    if (g->ext && name == g->ext_id) destroy_ext_manager(g);
    if (g->kde && name == g->kde_id) {
        wl_proxy_destroy(g->kde);
        g->kde = NULL;
    }
    if (g->compositor && name == g->compositor_id) {
        wl_compositor_destroy(g->compositor);
        g->compositor = NULL;
    }
    changed(g, previous);
}

static void release_globals(BackdropGlobals *g) {
    // GDK frees every proxy when it disconnects the display. Do not touch
    // display storage after its owner has marked the connection closed.
    if (!globals_live(g)) { free(g); return; }
    destroy_ext_manager(g);
    if (g->kde) wl_proxy_destroy(g->kde);
    if (g->compositor) wl_compositor_destroy(g->compositor);
    if (g->registry) wl_registry_destroy(g->registry);
    free(g);
}

static BackdropGlobals *globals_for(struct wl_display *display) {
    for (BackdropGlobals *g = displays; g; g = g->next)
        if (g->display == display && globals_live(g)) return g;
    BackdropGlobals *g = calloc(1, sizeof(*g));
    if (!g) return NULL;
    g->display = display;
    g->display_generation = rune_linux_wayland_bind_display(display);
    if (!g->display_generation) { free(g); return NULL; }
    // Do not run input callbacks reentrantly during startup. Switch the
    // live listeners to SDL's queue only after the initial capabilities.
    struct wl_event_queue *queue = wl_display_create_queue(display);
    if (!queue) goto fail;
    struct wl_display *wrapper = wl_proxy_create_wrapper(display);
    if (!wrapper) goto fail;
    wl_proxy_set_queue((struct wl_proxy *)wrapper, queue);
    g->registry = wl_display_get_registry(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    static const struct wl_registry_listener listener = {registry_global, registry_removed};
    if (!g->registry || wl_registry_add_listener(g->registry, &listener, g) ||
        wl_display_roundtrip_queue(display, queue) < 0 ||
        (g->ext && wl_display_roundtrip_queue(display, queue) < 0)) goto fail;
    wl_proxy_set_queue((struct wl_proxy *)g->registry, NULL);
    if (g->compositor) wl_proxy_set_queue((struct wl_proxy *)g->compositor, NULL);
    if (g->ext) wl_proxy_set_queue(g->ext, NULL);
    if (g->kde) wl_proxy_set_queue(g->kde, NULL);
    wl_event_queue_destroy(queue);
    g->next = displays;
    displays = g;
    return g;
fail:
    release_globals(g);
    if (queue) wl_event_queue_destroy(queue);
    return NULL;
}

#ifdef SDL_VIDEO_DRIVER_WAYLAND
static RuneLinuxBackdrop *open_surface(struct wl_display *display, struct wl_surface *surface,
                                       uint32_t id, uint32_t wake) {
    RuneLinuxBackdrop *b = calloc(1, sizeof(*b));
    if (!b) return NULL;
    BackdropGlobals *g = globals_for(display);
    if (!g) {
        free(b);
        return NULL;
    }
    b->globals = g;
    b->surface = surface;
    b->id = id;
    b->wake = wake;
    b->next = g->windows;
    g->windows = b;
    return b;
}
#endif

RuneLinuxBackdrop *rune_linux_backdrop_open_surface(void *display, void *surface, void *context,
                                                    void (*redraw)(void *)) {
    if (!display || !surface || !redraw || wl_display_get_error(display)) return NULL;
    RuneLinuxBackdrop *b = open_surface(display, surface, 0, 0);
    if (b) {
        b->globals->overlay_display = true;
        b->context = context;
        b->redraw = redraw;
    }
    return b;
}
RuneLinuxBackdrop *rune_linux_backdrop_open(RuneLinuxWindow *host) {
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    SDL_SysWMinfo info = {0};
    SDL_VERSION(&info.version);
    SDL_Window *window = host ? SDL_GetWindowFromID(rune_linux_id(host)) : NULL;
    if (window && SDL_GetWindowWMInfo(window, &info) && info.subsystem == SDL_SYSWM_WAYLAND &&
        info.info.wl.display && info.info.wl.surface) {
        return open_surface(info.info.wl.display, info.info.wl.surface,
                            rune_linux_id(host), rune_linux_wake_type(host));
    }
#else
    (void)host;
#endif
    return NULL;
}

void rune_linux_backdrop_close(RuneLinuxBackdrop *b) {
    if (!b) return;
    BackdropGlobals *g = b->globals;
    if (globals_live(g) && !wl_display_get_error(g->display)) {
        if (b->effect) rune_linux_backdrop_ext_destroy(b);
        if (b->blur) {
            rune_linux_backdrop_kde_unset(b);
            rune_linux_backdrop_kde_release(b);
        }
    } else if (globals_live(g)) {
        if (b->effect) wl_proxy_destroy(b->effect);
        if (b->blur) wl_proxy_destroy(b->blur);
    }
    RuneLinuxBackdrop **slot = &g->windows;
    while (*slot != b) slot = &(*slot)->next;
    *slot = b->next;
    free(b);
    // A hidden panel drops its surface and callback, not the display's
    // protocol bindings. The registry continues to observe hotplug events.
    if (g->windows || g->overlay_display) return;
    BackdropGlobals **entry = &displays;
    while (*entry != g) entry = &(*entry)->next;
    *entry = g->next;
    release_globals(g);
}

void rune_linux_backdrop_end_overlays(int (*display_open)(void *)) {
    BackdropGlobals **entry = &displays;
    while (*entry) {
        BackdropGlobals *g = *entry;
        if (!g->overlay_display) { entry = &g->next; continue; }
        g->overlay_display = false;
        if (display_open && !display_open(g->display)) g->display = NULL;
        if (g->windows) { entry = &g->next; continue; }
        *entry = g->next;
        release_globals(g);
    }
}

int32_t rune_linux_backdrop_protocol(const RuneLinuxBackdrop *b) {
    return b ? preferred(b->globals) : 0;
}

struct wl_region *rune_linux_backdrop_region(RuneLinuxBackdrop *b) {
    return b && globals_live(b->globals) && b->globals->compositor ? wl_compositor_create_region(b->globals->compositor) : NULL;
}

void rune_linux_backdrop_add(struct wl_region *region, int32_t x, int32_t y, int32_t w, int32_t h) {
    if (region && w > 0 && h > 0) wl_region_add(region, x, y, w, h);
}

void rune_linux_backdrop_release_region(struct wl_region *region) {
    if (region) wl_region_destroy(region);
}

bool rune_linux_backdrop_ext_create(RuneLinuxBackdrop *b) {
    if (!b || b->effect || preferred(b->globals) != 2) return false;
    b->effect = wl_proxy_marshal_constructor_versioned(b->globals->ext, 1, &ext_surface, 1, NULL, b->surface);
    return b->effect != NULL;
}

void rune_linux_backdrop_ext_set(RuneLinuxBackdrop *b, struct wl_region *region) {
    if (b && globals_live(b->globals) && b->effect) wl_proxy_marshal(b->effect, 1, region);
}

void rune_linux_backdrop_ext_destroy(RuneLinuxBackdrop *b) {
    if (!b || !globals_live(b->globals) || !b->effect) return;
    wl_proxy_marshal(b->effect, 0);
    wl_proxy_destroy(b->effect);
    b->effect = NULL;
}

bool rune_linux_backdrop_kde_create(RuneLinuxBackdrop *b) {
    if (!b || b->blur || preferred(b->globals) != 3) return false;
    b->blur = wl_proxy_marshal_constructor_versioned(b->globals->kde, 0, &kde_blur, 1, NULL, b->surface);
    return b->blur != NULL;
}

void rune_linux_backdrop_kde_set(RuneLinuxBackdrop *b, struct wl_region *region) {
    if (b && globals_live(b->globals) && b->blur) wl_proxy_marshal(b->blur, 1, region);
}

void rune_linux_backdrop_kde_commit(RuneLinuxBackdrop *b) {
    if (b && globals_live(b->globals) && b->blur) wl_proxy_marshal(b->blur, 0);
}

void rune_linux_backdrop_kde_unset(RuneLinuxBackdrop *b) {
    if (b && globals_live(b->globals) && b->blur && b->globals->kde) wl_proxy_marshal(b->globals->kde, 1, b->surface);
}

void rune_linux_backdrop_kde_release(RuneLinuxBackdrop *b) {
    if (!b || !globals_live(b->globals) || !b->blur) return;
    wl_proxy_marshal(b->blur, 2);
    wl_proxy_destroy(b->blur);
    b->blur = NULL;
}
#endif

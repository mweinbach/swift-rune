#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneLinuxWayland.h"
#include "RuneLinuxFlash.h"
#include "../CSDL2/shim.h"
#include <SDL2/SDL_syswm.h>

bool rune_linux_flash_shown(uint32_t id) {
    SDL_Window *window = SDL_GetWindowFromID(id);
    if (!window) return false;
    const Uint32 flags = SDL_GetWindowFlags(window);
    return !(flags & SDL_WINDOW_HIDDEN) && (flags & (SDL_WINDOW_SHOWN | SDL_WINDOW_MINIMIZED));
}

#ifdef SDL_VIDEO_DRIVER_WAYLAND
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <wayland-client.h>

// Shared scanner metadata in LinuxNotificationWindow.c.
extern const struct wl_interface rune_xdg_activation_interface;
extern const struct wl_interface rune_xdg_activation_token_interface;
enum { ActivationDestroy = 0, ActivationGetToken = 1, ActivationActivate = 2 };
enum { TokenSetSerial = 0, TokenSetAppID = 1, TokenSetSurface = 2, TokenCommit = 3, TokenDestroy = 4 };

struct RuneLinuxFlash {
    struct wl_display *display;
    uint64_t display_generation;
    struct wl_surface *surface;
    struct wl_event_queue *queue;
    struct wl_registry *registry;
    struct wl_proxy *activation;
    uint32_t activation_name;
    uint32_t *names;
    size_t count;
    struct wl_proxy *token;
    struct wl_callback *sync;
    char *value;
    bool synced;
    bool failed;
};

static void global(void *data, struct wl_registry *registry, uint32_t name,
                   const char *interface, uint32_t version) {
    RuneLinuxFlash *f = data;
    if (f->registry != registry || f->activation || !version ||
        strcmp(interface, rune_xdg_activation_interface.name)) return;
    uint32_t *names = realloc(f->names, (f->count + 1) * sizeof(uint32_t));
    if (!names) { f->failed = true; return; }
    f->names = names;
    f->names[f->count++] = name;
}

static void removed(void *data, struct wl_registry *registry, uint32_t name) {
    RuneLinuxFlash *f = data;
    if (f->registry != registry) return;
    if (f->activation && name == f->activation_name) f->failed = true;
    for (size_t i = 0; i < f->count; ++i) {
        if (f->names[i] != name) continue;
        memmove(f->names + i, f->names + i + 1, (--f->count - i) * sizeof(uint32_t));
        break;
    }
}

static void token_done(void *data, struct wl_proxy *proxy, const char *value) {
    RuneLinuxFlash *f = data;
    if (f->token != proxy || f->value) return;
    f->value = strdup(value ? value : "");
    if (!f->value) f->failed = true;
}

static void synced(void *data, struct wl_callback *callback, uint32_t serial) {
    (void)serial;
    RuneLinuxFlash *f = data;
    if (f->sync != callback) return;
    // done is a destructor event. Release the local proxy exactly once.
    wl_callback_destroy(callback);
    f->sync = NULL;
    f->synced = true;
}

static const struct wl_registry_listener registry_listener = { global, removed };
static const struct wl_callback_listener sync_listener = { synced };
static const struct {
    void (*done)(void *, struct wl_proxy *, const char *);
} token_listener = { token_done };

static bool drain(RuneLinuxFlash *f) {
    if (!rune_linux_wayland_display_matches(f->display, f->display_generation) || wl_display_get_error(f->display)) return false;
    int dispatched;
    do {
        dispatched = wl_display_dispatch_queue_pending(f->display, f->queue);
    } while (dispatched > 0);
    return dispatched == 0 && !f->failed;
}

static bool flush(RuneLinuxFlash *f) {
    return rune_linux_wayland_display_matches(f->display, f->display_generation) && !wl_display_get_error(f->display) &&
           (wl_display_flush(f->display) >= 0 || errno == EAGAIN);
}

// A display wrapper assigns the private queue at construction, before
// another display reader can queue a response on SDL's default queue.
static bool display_sync(RuneLinuxFlash *f, bool discover) {
    if (!rune_linux_wayland_display_matches(f->display, f->display_generation)) return false;
    struct wl_display *wrapper = wl_proxy_create_wrapper(f->display);
    if (!wrapper) return false;
    wl_proxy_set_queue((struct wl_proxy *)wrapper, f->queue);
    if (discover) f->registry = wl_display_get_registry(wrapper);
    if (f->registry) f->sync = wl_display_sync(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    if (!f->sync || (discover && wl_registry_add_listener(f->registry, &registry_listener, f) < 0))
        return false;
    return wl_callback_add_listener(f->sync, &sync_listener, f) == 0 && flush(f);
}

static RuneLinuxFlash *create_for_surface(struct wl_display *display, struct wl_surface *surface) {
    if (!display || !surface || wl_display_get_error(display)) return NULL;
    RuneLinuxFlash *f = calloc(1, sizeof *f);
    if (!f) return NULL;
    f->display = display;
    f->display_generation = rune_linux_wayland_bind_display(display);
    if (!f->display_generation) { free(f); return NULL; }
    f->surface = surface;
    f->queue = wl_display_create_queue(display);
    if (!f->queue) { free(f); return NULL; }
    return f;
}

RuneLinuxFlash *rune_linux_flash_create(uint32_t id) {
    SDL_Window *window = SDL_GetWindowFromID(id);
    SDL_SysWMinfo info = {0};
    SDL_VERSION(&info.version);
    if (!window || !SDL_GetWindowWMInfo(window, &info) || info.subsystem != SDL_SYSWM_WAYLAND)
        return NULL;
    return create_for_surface(info.info.wl.display, info.info.wl.surface);
}

bool rune_linux_flash_discover(RuneLinuxFlash *f) {
    return f && !f->registry && display_sync(f, true);
}

RuneLinuxFlash *rune_linux_activation_create(void *display, void *surface) {
    return create_for_surface(display, surface);
}

// A layer-shell role already knows the compositor's activation global. Borrow
// its registry to commit before a hide in the same turn destroys the surface.
// Responses belong to this request, independent of the toolkit event queue.
bool rune_linux_activation_bind(RuneLinuxFlash *f, void *registry, uint32_t name) {
    if (!f || !registry || !name || f->activation || f->registry || f->sync || !drain(f)) return false;
    struct wl_registry *wrapper = wl_proxy_create_wrapper(registry);
    if (!wrapper) return false;
    wl_proxy_set_queue((struct wl_proxy *)wrapper, f->queue);
    f->activation = wl_registry_bind(wrapper, name, &rune_xdg_activation_interface, 1);
    wl_proxy_wrapper_destroy(wrapper);
    return f->activation != NULL;
}

static bool request_token(RuneLinuxFlash *f, uint32_t serial, void *seat, const char *app_id,
                          bool surface_first) {
    if (!f || !f->activation || f->token || f->sync || !drain(f)) return false;
    f->token = wl_proxy_marshal_constructor(f->activation, ActivationGetToken,
                                             &rune_xdg_activation_token_interface, NULL);
    if (!f->token || wl_proxy_add_listener(f->token, (void (**)(void))&token_listener, f) < 0)
        return false;
    if (seat) wl_proxy_marshal(f->token, TokenSetSerial, serial, seat);
    if (surface_first) wl_proxy_marshal(f->token, TokenSetSurface, f->surface);
    if (app_id && *app_id) wl_proxy_marshal(f->token, TokenSetAppID, app_id);
    if (!surface_first) wl_proxy_marshal(f->token, TokenSetSurface, f->surface);
    wl_proxy_marshal(f->token, TokenCommit);
    return flush(f);
}

bool rune_linux_activation_request(RuneLinuxFlash *f, uint32_t serial, void *seat, const char *app_id) {
    return request_token(f, serial, seat, app_id, false);
}

bool rune_linux_window_token(RuneLinuxFlash *f, uint32_t serial, void *seat, const char *app_id) {
    return request_token(f, serial, seat, app_id, true);
}

bool rune_linux_flash_request(RuneLinuxFlash *f) {
    // Attention only. Never submit an input serial or an app id here.
    return rune_linux_activation_request(f, 0, NULL, NULL);
}

bool rune_linux_window_activate(RuneLinuxFlash *f, const char *token) {
    if (!f || !f->activation || !token || !*token || f->sync || !drain(f)) return false;
    wl_proxy_marshal(f->activation, ActivationActivate, token, f->surface);
    return flush(f);
}

bool rune_linux_flash_activate(RuneLinuxFlash *f, const char *token) {
    return rune_linux_window_activate(f, token) && display_sync(f, false);
}

int rune_linux_flash_poll(RuneLinuxFlash *f, const char **token) {
    if (token) *token = NULL;
    if (!f || !drain(f)) return RuneFlashFailed;
    if (f->synced) {
        f->synced = false;
        if (f->activation) return RuneFlashSynced;
        if (!f->count) return RuneFlashUnsupported;
        f->activation_name = f->names[0];
        f->activation = wl_registry_bind(f->registry, f->activation_name,
                                         &rune_xdg_activation_interface, 1);
        free(f->names);
        f->names = NULL;
        f->count = 0;
        return f->activation && flush(f) ? RuneFlashBound : RuneFlashFailed;
    }
    if (f->value) {
        if (token) *token = f->value;
        return RuneFlashToken;
    }
    return flush(f) ? RuneFlashWaiting : RuneFlashFailed;
}

void rune_linux_flash_cancel(RuneLinuxFlash *f) {
    if (!f || !rune_linux_wayland_display_matches(f->display, f->display_generation)) return;
    drain(f);
    if (f->sync) {
        wl_callback_destroy(f->sync);
        f->sync = NULL;
    }
    f->synced = false;
    if (f->token) {
        wl_proxy_marshal(f->token, TokenDestroy);
        wl_proxy_destroy(f->token);
        f->token = NULL;
    }
    free(f->value);
    f->value = NULL;
    // A successful bind outlives individual flashes so a second request
    // goes directly to get_activation_token. Discovery itself is cancellable.
    if (!f->activation && f->registry) {
        wl_registry_destroy(f->registry);
        f->registry = NULL;
        free(f->names);
        f->names = NULL;
        f->count = 0;
    }
    drain(f);
    flush(f);
}

void rune_linux_flash_destroy(RuneLinuxFlash *f) {
    if (!f) return;
    // The display may have disappeared without reporting a protocol error.
    if (!rune_linux_wayland_display_matches(f->display, f->display_generation)) {
        free(f->value);
        free(f->names);
        free(f);
        return;
    }
    rune_linux_flash_cancel(f);
    if (f->activation) {
        wl_proxy_marshal(f->activation, ActivationDestroy);
        wl_proxy_destroy(f->activation);
    }
    if (f->registry) wl_registry_destroy(f->registry);
    drain(f);
    flush(f);
    wl_event_queue_destroy(f->queue);
    free(f->names);
    free(f);
}
#else
RuneLinuxFlash *rune_linux_flash_create(uint32_t id) { (void)id; return NULL; }
RuneLinuxFlash *rune_linux_activation_create(void *display, void *surface) {
    (void)display; (void)surface; return NULL;
}
bool rune_linux_activation_bind(RuneLinuxFlash *f, void *registry, uint32_t name) {
    (void)f; (void)registry; (void)name; return false;
}
bool rune_linux_activation_request(RuneLinuxFlash *f, uint32_t serial, void *seat, const char *app_id) {
    (void)f; (void)serial; (void)seat; (void)app_id; return false;
}
bool rune_linux_window_token(RuneLinuxFlash *f, uint32_t serial, void *seat, const char *app_id) {
    (void)f; (void)serial; (void)seat; (void)app_id; return false;
}
bool rune_linux_window_activate(RuneLinuxFlash *f, const char *token) {
    (void)f; (void)token; return false;
}
bool rune_linux_flash_discover(RuneLinuxFlash *f) { (void)f; return false; }
bool rune_linux_flash_request(RuneLinuxFlash *f) { (void)f; return false; }
bool rune_linux_flash_activate(RuneLinuxFlash *f, const char *token) {
    (void)f; (void)token; return false;
}
int rune_linux_flash_poll(RuneLinuxFlash *f, const char **token) {
    (void)f; if (token) *token = NULL; return RuneFlashFailed;
}
void rune_linux_flash_cancel(RuneLinuxFlash *f) { (void)f; }
void rune_linux_flash_destroy(RuneLinuxFlash *f) { (void)f; }
#endif
#endif

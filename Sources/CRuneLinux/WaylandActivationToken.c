#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneLinuxActivationToken.h"
#include "../CSDL2/shim.h"
#include <SDL2/SDL_syswm.h>
#include <stdlib.h>
#include <string.h>
#ifdef SDL_VIDEO_DRIVER_WAYLAND
#include <errno.h>
#include <wayland-client.h>

/* Protocol metadata generated from WaylandActivationProtocol.inc in LinuxNotificationWindow.c. */
extern const struct wl_interface rune_xdg_activation_interface;
extern const struct wl_interface rune_xdg_activation_token_interface;

enum { ActivationDestroy = 0, ActivationGetToken = 1 };
enum { TokenSetSerial = 0, TokenSetAppId = 1, TokenSetSurface = 2, TokenCommit = 3, TokenDestroy = 4 };

struct RuneLinuxActivationToken {
    struct wl_display *display;
    struct wl_event_queue *queue;
    struct wl_proxy *activation;
    struct wl_proxy *token;
    char *value;
    int done;
};

static int wayland_info(uint32_t window_id, SDL_SysWMinfo *info) {
    SDL_Window *window = SDL_GetWindowFromID(window_id);
    if (!window) return 0;
    SDL_VERSION(&info->version);
    return SDL_GetWindowWMInfo(window, info) && info->subsystem == SDL_SYSWM_WAYLAND &&
           info->info.wl.display && info->info.wl.surface;
}

static void global(void *data, struct wl_registry *registry, uint32_t name,
                   const char *interface, uint32_t version) {
    struct wl_proxy **activation = data;
    if (!*activation && version && strcmp(interface, rune_xdg_activation_interface.name) == 0)
        *activation = wl_registry_bind(registry, name, &rune_xdg_activation_interface, 1);
}

static void removed(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data; (void)registry; (void)name;
}

static void token_done(void *data, struct wl_proxy *proxy, const char *token) {
    (void)proxy;
    struct RuneLinuxActivationToken *request = data;
    if (request->done) return;
    request->done = 1;
    request->value = strdup(token ? token : "");
}

struct TokenListener { void (*done)(void *, struct wl_proxy *, const char *); };
static const struct TokenListener token_listener = { token_done };

int rune_linux_activation_token_supported(uint32_t window_id) {
    SDL_SysWMinfo info = {0};
    return wayland_info(window_id, &info);
}

void rune_linux_activation_token_destroy(RuneLinuxActivationToken *request) {
    if (!request) return;
    if (request->token) {
        wl_proxy_marshal(request->token, TokenDestroy);
        wl_proxy_destroy(request->token);
    }
    if (request->activation) {
        wl_proxy_marshal(request->activation, ActivationDestroy);
        wl_proxy_destroy(request->activation);
    }
    wl_display_flush(request->display);
    if (request->queue) wl_event_queue_destroy(request->queue);
    free(request->value);
    free(request);
}

RuneLinuxActivationToken *rune_linux_activation_token_request(uint32_t window_id, const char *app_id) {
    SDL_SysWMinfo info = {0};
    if (!wayland_info(window_id, &info)) return NULL;
    struct wl_display *display = info.info.wl.display;
    if (wl_display_get_error(display)) return NULL;
    struct RuneLinuxActivationToken *request = calloc(1, sizeof *request);
    if (!request) return NULL;
    request->display = display;
    request->queue = wl_display_create_queue(display);
    if (!request->queue) { free(request); return NULL; }
    /* Bind the global on a private queue so neither this roundtrip nor later polls dispatch
     * SDL input (or another library's callbacks) reentrantly. */
    struct wl_display *wrapper = wl_proxy_create_wrapper(display);
    if (!wrapper) { rune_linux_activation_token_destroy(request); return NULL; }
    wl_proxy_set_queue((struct wl_proxy *)wrapper, request->queue);
    struct wl_registry *registry = wl_display_get_registry(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    if (registry) {
        static const struct wl_registry_listener listener = { global, removed };
        wl_registry_add_listener(registry, &listener, &request->activation);
        wl_display_roundtrip_queue(display, request->queue);
        wl_registry_destroy(registry);
    }
    if (!request->activation) { rune_linux_activation_token_destroy(request); return NULL; }

    /* begin_token_request order: get_activation_token, [set_serial], set_surface, [set_app_id],
     * commit, then a non-blocking flush. No input serial is tracked on the SDL host. */
    request->token = wl_proxy_marshal_constructor(request->activation, ActivationGetToken,
                                                  &rune_xdg_activation_token_interface, NULL);
    if (!request->token) { rune_linux_activation_token_destroy(request); return NULL; }
    wl_proxy_add_listener(request->token, (void (**)(void))&token_listener, request);
    wl_proxy_marshal(request->token, TokenSetSurface, info.info.wl.surface);
    if (app_id && *app_id) wl_proxy_marshal(request->token, TokenSetAppId, app_id);
    wl_proxy_marshal(request->token, TokenCommit);
    if (wl_display_flush(display) < 0 && errno != EAGAIN) {
        rune_linux_activation_token_destroy(request);
        return NULL;
    }
    return request;
}

int rune_linux_activation_token_poll(RuneLinuxActivationToken *request, char **token) {
    if (token) *token = NULL;
    if (!request) return -1;
    if (!request->done) {
        if (wl_display_get_error(request->display)) return -1;
        /* SDL reads the socket during its own event pump; only dispatch what is queued. */
        if (wl_display_dispatch_queue_pending(request->display, request->queue) < 0) return -1;
    }
    if (!request->done) return 0;
    if (token) {
        *token = request->value;
        request->value = NULL;
    }
    return 1;
}

void rune_linux_activation_token_free_string(char *token) { free(token); }

#else
int rune_linux_activation_token_supported(uint32_t window_id) { (void)window_id; return 0; }
RuneLinuxActivationToken *rune_linux_activation_token_request(uint32_t window_id, const char *app_id) {
    (void)window_id; (void)app_id; return NULL;
}
int rune_linux_activation_token_poll(RuneLinuxActivationToken *request, char **token) {
    (void)request; if (token) *token = NULL; return -1;
}
void rune_linux_activation_token_free_string(char *token) { free(token); }
void rune_linux_activation_token_destroy(RuneLinuxActivationToken *request) { (void)request; }
#endif
#endif

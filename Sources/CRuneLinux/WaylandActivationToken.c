#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneLinuxActivationToken.h"
#include "RuneLinuxFlash.h"
#include "../CSDL2/shim.h"
#include <SDL2/SDL_syswm.h>
#include <stdlib.h>
#include <string.h>
#ifdef SDL_VIDEO_DRIVER_WAYLAND
#include "LinuxPopupWaylandInternal.h"

struct RuneLinuxActivationToken {
    RuneLinuxFlash *wire;
    uint32_t window_id, global;
    char *app_id;
    bool binding;
};

static int wayland_info(uint32_t window_id, SDL_SysWMinfo *info) {
    SDL_Window *window = SDL_GetWindowFromID(window_id);
    if (!window) return 0;
    SDL_VERSION(&info->version);
    return SDL_GetWindowWMInfo(window, info) && info->subsystem == SDL_SYSWM_WAYLAND &&
           info->info.wl.display && info->info.wl.surface;
}

// The popup input observer is present even with no open popups. Borrow
// this window's registry and seat for the duration of one request only.
static RuneLinuxPopupGroup *input_group(uint32_t window_id) {
    SDL_Window *window = SDL_GetWindowFromID(window_id);
    if (!window) return NULL;
    RuneLinuxPopupGroup *group = SDL_GetWindowData(window, RUNE_WAYLAND_INPUT_GROUP);
    if (!group || !group->wayland || group->disconnected || group->window != window ||
        group->id != window_id || !group->wl) return NULL;
    struct PopupWaylandGroup *wl = group->wl;
    if (!popup_wl_alive(wl) || wl_display_get_error(wl->display) ||
        wl_display_dispatch_queue_pending(wl->display, wl->queue) < 0) return NULL;
    return group;
}

int rune_linux_activation_input(uint32_t window_id, uint32_t *seat, uint32_t *serial, uint32_t *surface) {
    RuneLinuxPopupGroup *group = input_group(window_id);
    RuneLinuxSerialValue input = {0};
    struct wl_surface *source = NULL;
    if (!group || !group->wl->activation_name || !seat || !serial || !surface ||
        !popup_wl_activation_input(group, &input, &source)) return 0;
    *seat = input.seat;
    *serial = input.serial;
    *surface = popup_wl_id(source);
    return 1;
}

int rune_linux_activation_token_supported(uint32_t window_id) {
    SDL_SysWMinfo info = {0};
    return wayland_info(window_id, &info);
}

void rune_linux_activation_token_destroy(RuneLinuxActivationToken *request) {
    if (!request) return;
    rune_linux_flash_destroy(request->wire);
    free(request->app_id);
    free(request);
}

static RuneLinuxActivationToken *begin_request(uint32_t id, const char *app_id,
                                               bool require_input, uint32_t seat, uint32_t serial) {
    RuneLinuxPopupGroup *group = input_group(id);
    RuneLinuxSerialValue input = {0};
    struct wl_surface *source = NULL;
    struct wl_seat *sender = group ? popup_wl_activation_input(group, &input, &source) : NULL;
    if (require_input && (!sender || input.seat != seat || input.serial != serial))
        return NULL;
    RuneLinuxActivationToken *request = calloc(1, sizeof *request);
    if (!request) return NULL;
    request->window_id = id;
    if (group && group->wl->activation_name) {
        struct PopupWaylandGroup *wl = group->wl;
        request->global = wl->activation_name;
        request->wire = rune_linux_activation_create(wl->display, sender ? source : wl->owner);
        if (!rune_linux_activation_bind(request->wire, wl->registry, request->global) ||
            !rune_linux_window_token(request->wire, input.serial, sender, app_id)) goto fail;
    } else {
        if (require_input || (group && group->wl->ready)) goto fail;
        // A link opened while the window is still mapping can wait for
        // discovery on its own queue within the link's existing budget.
        request->wire = rune_linux_flash_create(id);
        if (!rune_linux_flash_discover(request->wire)) goto fail;
        request->binding = true;
        if (app_id && *app_id && !(request->app_id = strdup(app_id))) goto fail;
    }
    return request;
fail:
    rune_linux_activation_token_destroy(request);
    return NULL;
}

RuneLinuxActivationToken *rune_linux_activation_begin(uint32_t window_id, uint32_t seat, uint32_t serial,
                                                       const char *app_id) {
    return begin_request(window_id, app_id, true, seat, serial);
}

RuneLinuxActivationToken *rune_linux_activation_token_request(uint32_t window_id, const char *app_id) {
    return begin_request(window_id, app_id, false, 0, 0);
}

int rune_linux_activation_send(uint32_t window_id, const char *token) {
    if (!token || !*token) return -1;
    RuneLinuxPopupGroup *group = input_group(window_id);
    if (!group) return -1;
    struct PopupWaylandGroup *wl = group->wl;
    if (!wl->activation_name) return wl->ready ? -1 : 0;
    RuneLinuxFlash *wire = rune_linux_activation_create(wl->display, wl->owner);
    bool sent = rune_linux_activation_bind(wire, wl->registry, wl->activation_name) &&
                rune_linux_window_activate(wire, token);
    rune_linux_flash_destroy(wire);
    return sent ? 1 : -1;
}

int rune_linux_activation_token_poll(RuneLinuxActivationToken *request, char **token) {
    if (token) *token = NULL;
    if (!request) return -1;
    const char *value = NULL;
    int status = rune_linux_flash_poll(request->wire, &value);
    if (status == RuneFlashToken && value) {
        if (token && !(*token = strdup(value))) return -1;
        return 1;
    }
    if (request->global) {
        RuneLinuxPopupGroup *group = input_group(request->window_id);
        if (!group || group->wl->activation_name != request->global) return -1;
    }
    if (status == RuneFlashBound && request->binding) {
        request->binding = false;
        return rune_linux_window_token(request->wire, 0, NULL, request->app_id) ? 0 : -1;
    }
    return status == RuneFlashWaiting ? 0 : -1;
}

#else
int rune_linux_activation_token_supported(uint32_t window_id) { (void)window_id; return 0; }
int rune_linux_activation_input(uint32_t id, uint32_t *seat, uint32_t *serial, uint32_t *surface) {
    (void)id; (void)seat; (void)serial; (void)surface; return 0;
}
RuneLinuxActivationToken *rune_linux_activation_begin(uint32_t id, uint32_t seat,
                                                       uint32_t serial, const char *app_id) {
    (void)id; (void)seat; (void)serial; (void)app_id; return NULL;
}
int rune_linux_activation_send(uint32_t id, const char *token) { (void)id; (void)token; return -1; }
RuneLinuxActivationToken *rune_linux_activation_token_request(uint32_t window_id, const char *app_id) {
    (void)window_id; (void)app_id; return NULL;
}
int rune_linux_activation_token_poll(RuneLinuxActivationToken *request, char **token) {
    (void)request; if (token) *token = NULL; return -1;
}
void rune_linux_activation_token_destroy(RuneLinuxActivationToken *request) { (void)request; }
#endif
void rune_linux_activation_token_free_string(char *token) { free(token); }
#endif

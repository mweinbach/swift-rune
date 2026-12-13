#pragma once
#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneLinuxWayland.h"
#include "LinuxPopupInternal.h"
#include <wayland-client.h>
#include <wayland-egl.h>

struct PopupWaylandGroup {
    struct wl_display *display;
    uint64_t display_generation;
    struct wl_event_queue *queue;
    struct wl_registry *registry;
    struct wl_compositor *compositor;
    struct wl_proxy *shell, *viewporter, *fractional;
    struct wl_surface *owner;
    RuneLinuxSerialObserver serial_observer;
    void *serial_context;
    RuneLinuxPopupGroup *next_source;
    bool focused;
    uint32_t owner_id, grab_surface;
    uint64_t input_generation;
    uint32_t activation_name;
    struct PopupWaylandSeat *seats;
    struct wl_callback *registrySync;
    bool ready, inputs_active, display_dead;
};

static inline bool popup_wl_alive(const struct PopupWaylandGroup *wl) {
    return wl && rune_linux_wayland_display_matches(wl->display, wl->display_generation);
}

struct PopupWayland {
    struct wl_surface *surface;
    struct wl_proxy *role, *shell, *viewport, *fractional;
    struct wl_egl_window *drawable;
    struct wl_callback *frame;
    int32_t x, y, width, height;
    uint32_t token, scale120;
    bool ack_pending, geometry_pending;
    float scale;
};

static inline uint32_t popup_wl_id(struct wl_surface *surface) {
    return surface ? wl_proxy_get_id((struct wl_proxy *)surface) : 0;
}
static inline void popup_wl_observe(RuneLinuxPopupGroup *group, RuneLinuxSerialEvent event, uint32_t seat,
                                   uint32_t surface, uint32_t value, bool down) {
    struct PopupWaylandGroup *wl = group->wl;
    if (wl->serial_observer) wl->serial_observer(wl->serial_context, event, seat, surface, value, down, NULL);
}

void popup_wl_surface_destroyed(RuneLinuxPopupGroup *group, struct wl_surface *surface, uint32_t id);
struct wl_seat *popup_wl_live_seat(RuneLinuxPopupGroup *group, uint32_t name);
void popup_wl_forget_surface(RuneLinuxPopupGroup *group, struct wl_surface *surface);
void popup_wl_seat(RuneLinuxPopupGroup *group, uint32_t name, uint32_t version);
void popup_wl_seat_removed(RuneLinuxPopupGroup *group, uint32_t name);
void popup_wl_sync_inputs(RuneLinuxPopupGroup *group);
void popup_wl_seat_close(RuneLinuxPopupGroup *group);
void popup_wl_seat_forget(RuneLinuxPopup *popup);
void popup_wl_repeat(RuneLinuxPopupGroup *group);
bool popup_wl_latest(RuneLinuxPopupGroup *group, RuneLinuxPopupInput *out);
struct wl_seat *popup_wl_activation_input(RuneLinuxPopupGroup *group, RuneLinuxSerialValue *input,
                                         struct wl_surface **source);
struct wl_seat *popup_wl_seat_for_grab(RuneLinuxPopupGroup *group, const RuneLinuxPopupInput *serial);
#endif

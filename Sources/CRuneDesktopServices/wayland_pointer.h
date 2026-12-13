#ifndef RUNE_WAYLAND_POINTER_H
#define RUNE_WAYLAND_POINTER_H
#include <wayland-client.h>
#include "RuneDesktopServices.h"

// A display's clipboard/drag seat already owns a dedicated wl_pointer.
// Keep entry serials separate from button serials used for move and drag.
struct RuneWaylandPointer {
    struct wl_proxy *warp, *constraints, *relative_manager;
    uint32_t warp_name, constraints_name, relative_name;
    struct wl_surface *focus;
    uint32_t pointer_enter_serial;
    struct wl_proxy *constraint;
    struct wl_surface *constrained;
    uint32_t grab_owner;
    int grab_mode;
    struct wl_proxy *relative;
    struct wl_surface *observed;
    uint32_t relative_owner, wake_type;
    RuneWaylandRelativeSink sink;
};

void rune_pointer_global(struct RuneWaylandPointer *, struct wl_registry *, uint32_t name, const char *type, uint32_t version);
void rune_pointer_remove(struct RuneWaylandPointer *, uint32_t name);
void rune_pointer_reset(struct RuneWaylandPointer *);
void rune_pointer_close(struct RuneWaylandPointer *);
int rune_pointer_position(struct RuneWaylandPointer *, struct wl_display *, struct wl_pointer *,
                          struct wl_surface *, double x, double y, int width, int height);
int rune_pointer_grab(struct RuneWaylandPointer *, struct wl_display *, struct wl_pointer *,
                      struct wl_surface *, uint32_t owner, int mode);
int rune_pointer_relative(struct RuneWaylandPointer *, struct wl_display *, struct wl_pointer *,
                          struct wl_surface *, uint32_t owner, uint32_t wake_type, RuneWaylandRelativeSink sink);
#endif

#ifndef RUNE_WAYLAND_PAYLOAD_H
#define RUNE_WAYLAND_PAYLOAD_H
#include "services_internal.h"
#include "wayland_drag.h"

int rune_wayland_payload_context(uint32_t window, struct RuneWaylandDragContext *out);
void rune_wayland_payload_close(RuneWaylandPayloadChannel *);
void rune_wayland_payload_check_display(RuneWaylandPayloadChannel *);
void rune_wayland_payload_seat_removed(RuneWaylandPayloadChannel *);
void rune_wayland_payload_cancel_local(RuneWaylandPayloadChannel *, uint32_t serial);
int rune_wayland_payload_enter(RuneWaylandPayloadChannel *, struct wl_surface *, uint32_t serial,
                                struct wl_data_offer *, GPtrArray *mimes, uint32_t selected, float x, float y);
void rune_wayland_payload_motion(RuneWaylandPayloadChannel *, float x, float y);
void rune_wayland_payload_action(RuneWaylandPayloadChannel *, struct wl_data_offer *, uint32_t selected);
void rune_wayland_payload_leave(RuneWaylandPayloadChannel *);
int rune_wayland_payload_drop(RuneWaylandPayloadChannel *);
#endif

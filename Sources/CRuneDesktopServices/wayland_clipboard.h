#ifndef RUNE_WAYLAND_CLIPBOARD_H
#define RUNE_WAYLAND_CLIPBOARD_H
#include "services_internal.h"
struct RuneWaylandBoard;
struct RuneWaylandBoard *rune_wayland_board_open(uint32_t window_id);
/* Like SDL's data device, the layer-shell data device shares its toolkit's
   wl_display, while all its proxies have their own event queue. */
struct wl_display;
struct RuneWaylandBoard *rune_wayland_board_open_overlay(struct wl_display *);
void rune_wayland_board_activation_watch(struct RuneWaylandBoard *, void *surface, int enabled);
void *rune_wayland_board_activation_input(struct RuneWaylandBoard *, void *surface, uint32_t *serial);
int rune_wayland_board_owns(struct RuneWaylandBoard *);
int rune_wayland_board_owns_primary(struct RuneWaylandBoard *);
int rune_wayland_board_offer_primary(struct RuneWaylandBoard *, void *, RunePrimaryProvide, RuneMimeDispose);
void rune_wayland_board_serve_primary(struct RuneWaylandBoard *);
int rune_wayland_board_focused(struct RuneWaylandBoard *);
int rune_wayland_board_can_write(struct RuneWaylandBoard *);
int rune_wayland_board_dead(struct RuneWaylandBoard *);
void rune_wayland_board_close(struct RuneWaylandBoard *);
void rune_wayland_board_pump(struct RuneWaylandBoard *);
int rune_wayland_board_altgr(struct RuneWaylandBoard *);
int rune_wayland_board_position(struct RuneWaylandBoard *, uint32_t window_id, double x, double y);
int rune_wayland_board_grab(struct RuneWaylandBoard *, uint32_t window_id, int mode);
int rune_wayland_board_motion(struct RuneWaylandBoard *, uint32_t window_id, uint32_t wake_type, RuneWaylandRelativeSink sink);
int rune_wayland_board_wheel(struct RuneWaylandBoard *, uint32_t window_id, float x, float y, float *dx, float *dy, int *phase);
int64_t rune_wayland_board_write(struct RuneWaylandBoard *, const RuneMimeData *, int concealed);
void rune_wayland_board_read(struct RuneWaylandBoard *, RuneMimeData *);
void rune_wayland_board_write_primary(struct RuneWaylandBoard *, const uint8_t *, size_t);
void rune_wayland_board_read_primary(struct RuneWaylandBoard *, RunePrimaryReply, void *);
void rune_wayland_board_read_primary_format(struct RuneWaylandBoard *, const char *mime, RunePrimaryReply, void *);
int64_t rune_wayland_board_revision(struct RuneWaylandBoard *);
int rune_wayland_board_clear(struct RuneWaylandBoard *, int64_t expected);
#endif

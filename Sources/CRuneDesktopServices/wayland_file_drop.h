#ifndef RUNE_WAYLAND_FILE_DROP_H
#define RUNE_WAYLAND_FILE_DROP_H
#include <glib.h>
#include <wayland-client.h>
#include <stdint.h>
void rune_wayland_drop_register(uint32_t window);
void rune_wayland_drop_unregister(uint32_t window);
uint32_t rune_wayland_window_id(struct wl_surface *);
/* A nonzero return transfers the data offer to the window. */
uint32_t rune_wayland_drop_enter(struct wl_surface *surface, struct wl_data_offer *offer,
    struct wl_display *display, uint32_t serial, int allowed, GPtrArray *formats,
    int has_actions, uint32_t actions, uint32_t selected, float x, float y);
void rune_wayland_drop_leave(uint32_t window);
void rune_wayland_drop_motion(uint32_t window, float x, float y);
void rune_wayland_drop_receive(uint32_t window);
void rune_wayland_drop_action(struct wl_data_offer *, uint32_t action, int is_mask);
void rune_wayland_drop_disconnect(struct wl_display *display, uint64_t generation);
#endif

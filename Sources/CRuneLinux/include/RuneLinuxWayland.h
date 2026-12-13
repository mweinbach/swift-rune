#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

struct wl_display;
// The video owner registers a fresh connection and invalidates it before
// disconnect. Borrowed proxies store the generation obtained at bind time.
// These lookups never dereference the display. The UI owner still serializes
// proxy calls with teardown and joins any display workers before disconnect.
uint64_t rune_linux_wayland_mark_display_live(struct wl_display *display);
void rune_linux_wayland_mark_display_dead(struct wl_display *display);
uint64_t rune_linux_wayland_bind_display(struct wl_display *display);
bool rune_linux_wayland_display_alive(struct wl_display *display);
bool rune_linux_wayland_display_matches(struct wl_display *display, uint64_t generation);

#ifdef __cplusplus
}
#endif

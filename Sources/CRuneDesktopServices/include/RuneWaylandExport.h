#ifndef RUNE_WAYLAND_EXPORT_H
#define RUNE_WAYLAND_EXPORT_H
#include <stdint.h>
#if defined(__linux__) && !defined(__ANDROID__)
#ifdef __cplusplus
extern "C" {
#endif

/* UI-thread exports over the app-owned wl_display. The registry sync is only
   used on initial open. take_handle never reads the display or waits. */
typedef struct RuneWaylandExport RuneWaylandExport;
int rune_linux_parent_ids(uint32_t id, uint32_t *xid, uintptr_t *display, uintptr_t *surface);
RuneWaylandExport *rune_wayland_export_open(uintptr_t display);
uint32_t rune_wayland_export_toplevel(RuneWaylandExport *, uintptr_t surface);
char *rune_wayland_export_take_handle(RuneWaylandExport *, uint32_t object_id);
void rune_wayland_export_destroy(RuneWaylandExport *, uint32_t object_id, int flush);
int rune_wayland_export_dead(RuneWaylandExport *);
void rune_wayland_export_disarm(RuneWaylandExport *);
void rune_wayland_export_close(RuneWaylandExport *);

#ifdef __cplusplus
}
#endif
#endif
#endif

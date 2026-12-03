#pragma once
#include <stdint.h>

typedef struct RuneLinuxOverlay RuneLinuxOverlay;
typedef enum {
    RuneOverlayDraw, RuneOverlayMotion, RuneOverlayLeave, RuneOverlayButton, RuneOverlayWheel,
    RuneOverlayKey, RuneOverlayFocus, RuneOverlayLost, RuneOverlayMonitor, RuneOverlayDue, RuneOverlayGLGone,
    RuneOverlayClosed, RuneOverlayGeometry, RuneOverlayPollGPU,
    /* Outside-press catcher surface (`1c21eea40`): configure carries width/height; motion uses
     * active = 1 for enter; button carries code + active (pressed); touch carries code = id and
     * active = 1 down, 2 motion, 0 up, -1 cancel. */
    RuneOverlayOutsideConfigure, RuneOverlayOutsideClosed, RuneOverlayOutsideMotion,
    RuneOverlayOutsideLeave, RuneOverlayOutsideButton, RuneOverlayOutsideTouch,
    /* Touchpad pinch (`9c5896382`, GDK binds zwp_pointer_gestures_v1): code = phase (0 begin,
     * 1 update, 2 end, 3 cancel), dx = cumulative scale, dy = clockwise angle delta in degrees. */
    RuneOverlayPinch
} RuneOverlayEventKind;
typedef struct {
    RuneOverlayEventKind kind;
    int active, code, scale, width, height;
    unsigned modifiers, unicode;
    double x, y, dx, dy;
} RuneOverlayEvent;
typedef int (*RuneOverlayDispatch)(void *, const RuneOverlayEvent *);
typedef struct { int x, y, width, height; } RuneOverlayRect;
typedef enum { RuneOverlayX11, RuneOverlayLayer, RuneOverlayXWayland } RuneOverlayBackend;
/* zwlr_layer_surface_v1 configure inputs (`LayerGeometry`, `ae992b12f`). `anchor` uses
 * GTK_LAYER_SHELL_EDGE bits LEFT=1, RIGHT=2, TOP=4, BOTTOM=8; a 0 width/height axis is
 * compositor-sized. */
typedef struct { int layer, zone, anchor, top, right, bottom, left, width, height; } RuneOverlayLayerGeometry;

RuneLinuxOverlay *rune_overlay_new(const char *name, int allow_xwayland, void *context, RuneOverlayDispatch dispatch);
const char *rune_overlay_error(void);
RuneOverlayBackend rune_overlay_backend(RuneLinuxOverlay *);
uint32_t rune_overlay_xid(RuneLinuxOverlay *);
int rune_overlay_has_keys(RuneLinuxOverlay *);
int rune_overlay_supports_idle_inhibit(RuneLinuxOverlay *);
int rune_overlay_set_inhibit_idle(RuneLinuxOverlay *, int inhibit);
int rune_overlay_make_current(RuneLinuxOverlay *);
int rune_overlay_uses_gles(RuneLinuxOverlay *);
int rune_overlay_scale(RuneLinuxOverlay *);
int rune_overlay_wayland_session(void);
void rune_overlay_park(RuneLinuxOverlay *);
int rune_overlay_origin(RuneLinuxOverlay *, int32_t *x, int32_t *y, int32_t *primary_x, int32_t *primary_y);
void *rune_overlay_gl_proc(const char *);
void rune_overlay_free(RuneLinuxOverlay *);
void rune_overlay_monitor(RuneLinuxOverlay *, int index, int under_pointer, const char *name, RuneOverlayRect *out);
void rune_overlay_place(RuneLinuxOverlay *, RuneOverlayRect rect, int full, int follow);
void rune_overlay_place_layer(RuneLinuxOverlay *, const RuneOverlayLayerGeometry *geometry);
int rune_overlay_monitor_count(RuneLinuxOverlay *);
int rune_overlay_monitor_index(RuneLinuxOverlay *);
/* Pointer in current-monitor logical points on X11/XWayland; 0 when unknown or elsewhere. */
int rune_overlay_pointer_local(RuneLinuxOverlay *, double *x, double *y);
int rune_overlay_supports_outside(RuneLinuxOverlay *);
int rune_overlay_outside_create(RuneLinuxOverlay *, const char *name_space, int monitor_index);
int rune_overlay_outside_map(RuneLinuxOverlay *, const RuneOverlayRect *rects, int count);
void rune_overlay_outside_destroy(RuneLinuxOverlay *);
void rune_overlay_observe_regions(RuneLinuxOverlay *, int enabled);
void rune_overlay_level(RuneLinuxOverlay *, int level);
void rune_overlay_input(RuneLinuxOverlay *, int all, const RuneOverlayRect *, int count);
void rune_overlay_focus(RuneLinuxOverlay *);
void rune_overlay_show(RuneLinuxOverlay *, int show, double seconds);
void rune_overlay_redraw(RuneLinuxOverlay *);
void rune_overlay_schedule(RuneLinuxOverlay *, double delay);
void rune_overlay_schedule_gpu_poll(RuneLinuxOverlay *);
void rune_overlay_cursor(RuneLinuxOverlay *, const char *name);
void rune_overlay_image_cursor(RuneLinuxOverlay *, const uint8_t *rgba, int w, int h, int width, int height, int x, int y);
void rune_overlay_pump(void);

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
    RuneOverlayPinch,
    RuneOverlayText, RuneOverlayPreedit, RuneOverlayUnmapping, RuneOverlayFollow
} RuneOverlayEventKind;
typedef struct {
    RuneOverlayEventKind kind;
    int active, code, scale, width, height;
    unsigned modifiers, unicode;
    double x, y, dx, dy;
    int monitor_index; /* identifies the outside catcher that delivered an event */
    /* Key events use an SDL scancode and layout base symbol. GTK owns
     * the UTF-8 string until dispatch returns. start is a scalar offset. */
    int scan, keycode, repeated, start;
    const char *text;
    uint64_t pointer_id;
    int contact; /* 0 mouse, 1 touch, 2 pen, 3 eraser */
    int has_pressure, has_slider, barrel;
    double pressure, tilt_x, tilt_y, twist, slider;
} RuneOverlayEvent;
typedef int (*RuneOverlayDispatch)(void *, const RuneOverlayEvent *);
typedef struct { int x, y, width, height; } RuneOverlayRect;
typedef enum { RuneOverlayX11, RuneOverlayLayer, RuneOverlayXWayland, RuneOverlayLock, RuneOverlayToplevel } RuneOverlayBackend;
/* zwlr_layer_surface_v1 configure inputs (`LayerGeometry`, `ae992b12f`). `anchor` uses
 * GTK_LAYER_SHELL_EDGE bits LEFT=1, RIGHT=2, TOP=4, BOTTOM=8; a 0 width/height axis is
 * compositor-sized. */
typedef struct { int layer, zone, anchor, top, right, bottom, left, width, height; } RuneOverlayLayerGeometry;

RuneLinuxOverlay *rune_overlay_new(const char *name, int allow_xwayland, void *context, RuneOverlayDispatch dispatch);
/* Lock windows claim a custom surface before their first commit. No layer-shell
 * or X11 fallback is permitted. Size comes exclusively from the lock role. */
void *rune_overlay_lock_display(void);
RuneLinuxOverlay *rune_overlay_new_lock(const char *name, void *context, RuneOverlayDispatch dispatch);
void *rune_overlay_lock_output(RuneLinuxOverlay *);
void *rune_overlay_lock_surface(RuneLinuxOverlay *);
int rune_overlay_lock_size(RuneLinuxOverlay *, uint32_t width, uint32_t height);
void rune_overlay_lock_pump(void);
const char *rune_overlay_error(void);
RuneOverlayBackend rune_overlay_backend(RuneLinuxOverlay *);
void *rune_overlay_wayland_display(RuneLinuxOverlay *);
/* A compositor reply after GTK unmaps/destroys the layer. Only GDK reads the
   connection. Poll dispatches this ticket's private queue and never waits. */
typedef struct RuneOverlayHideSync RuneOverlayHideSync;
RuneOverlayHideSync *rune_overlay_hide_sync_begin(void *wayland_display);
int rune_overlay_hide_sync_poll(RuneOverlayHideSync *); /* pending 0, answered 1, lost -1 */
void rune_overlay_hide_sync_cancel(RuneOverlayHideSync *);
void *rune_overlay_wayland_surface(RuneLinuxOverlay *);
void *rune_overlay_activation_registry(RuneLinuxOverlay *, uint32_t *name);
/* Borrowed GtkWindow. Disconnect its drag source before freeing the host. */
void *rune_overlay_drag_widget(RuneLinuxOverlay *);
int rune_overlay_drag_preview(RuneLinuxOverlay *, int *width, int *height);
uint32_t rune_overlay_xid(RuneLinuxOverlay *);
void rune_overlay_set_app_id(RuneLinuxOverlay *, const char *);
int rune_overlay_has_keys(RuneLinuxOverlay *);
uint32_t rune_overlay_layer_version(RuneLinuxOverlay *);
void rune_overlay_set_keyboard(RuneLinuxOverlay *, int mode);
void rune_overlay_ime_reset(RuneLinuxOverlay *);
int rune_overlay_ime_composing(const RuneLinuxOverlay *);
void rune_overlay_ime_allow(RuneLinuxOverlay *, int allowed);
void rune_overlay_ime_purpose(RuneLinuxOverlay *, int purpose);
void rune_overlay_ime_cursor(RuneLinuxOverlay *, int x, int y, int width, int height);
int rune_overlay_supports_shortcuts_inhibit(RuneLinuxOverlay *);
int rune_overlay_set_inhibit_shortcuts(RuneLinuxOverlay *, int inhibit);
/* The watchdog borrows this fd. Stop and join it before freeing the overlay. */
int rune_overlay_watchdog_fd(RuneLinuxOverlay *);
int rune_overlay_watchdog_release(RuneLinuxOverlay *);
int rune_overlay_supports_idle_inhibit(RuneLinuxOverlay *);
int rune_overlay_set_inhibit_idle(RuneLinuxOverlay *, int inhibit);
int rune_overlay_make_current(RuneLinuxOverlay *);
int rune_overlay_uses_gles(RuneLinuxOverlay *);
int rune_overlay_scale(RuneLinuxOverlay *);
void rune_overlay_globals_end(void);
int rune_overlay_wayland_display_open(void *display);
/* Fractional layer rendering keeps input and placement in compositor units. */
uint32_t rune_overlay_fractional_scale(RuneLinuxOverlay *);
int rune_overlay_present(RuneLinuxOverlay *);
int rune_overlay_wayland_session(void);
void rune_overlay_park(RuneLinuxOverlay *);
int rune_overlay_origin(RuneLinuxOverlay *, int32_t *x, int32_t *y, int32_t *primary_x, int32_t *primary_y);
void *rune_overlay_gl_proc(const char *);
void rune_overlay_free(RuneLinuxOverlay *);
int rune_overlay_monitor_for_output(RuneLinuxOverlay *, uint32_t output);
/* The XWayland fallback uses an independent X11 screen, possibly at a
 * different resolution and DPI than SDL's Wayland output. */
typedef struct {
    double x, y, width, height;
    uint32_t output, crtc;
    int primary;
    char name[256];
} RuneOverlayXMonitor;
/* Query GDK's cached bounds on pointer motion. Only explicit target
 * resolution needs the full RandR name and CRTC round trips below. */
int rune_overlay_x11_monitor_geometry(RuneLinuxOverlay *, int index, RuneOverlayXMonitor *);
int rune_overlay_x11_monitor(RuneLinuxOverlay *, int index, RuneOverlayXMonitor *);
/* Wayland samples use the default GTK display's output indices. The
 * XWayland fallback has its own display and can enumerate a different order. */
int rune_overlay_wayland_monitor_count(void);
int rune_overlay_wayland_monitor(int index, RuneOverlayRect *logical, int *scale);
const char *rune_overlay_x11_resources(RuneLinuxOverlay *);
void rune_overlay_x11_discard_input(RuneLinuxOverlay *);
void rune_overlay_monitor(RuneLinuxOverlay *, int index, int under_pointer, const char *name, RuneOverlayRect *out);
enum { RuneOverlayFollowDisplay = 1, RuneOverlayFollowMotion = 2 };
void rune_overlay_place(RuneLinuxOverlay *, RuneOverlayRect rect, int full, int follow);
void rune_overlay_follow_move(RuneLinuxOverlay *, int x, int y);
void rune_overlay_place_layer(RuneLinuxOverlay *, const RuneOverlayLayerGeometry *geometry);
int rune_overlay_monitor_count(RuneLinuxOverlay *);
int rune_overlay_monitor_index(RuneLinuxOverlay *);
int rune_overlay_pointer_monitor(RuneLinuxOverlay *);
uint32_t rune_overlay_refresh_millihz(RuneLinuxOverlay *);
/* A GTK popup has no WM frame. Move its X11 window while the native primary
 * button grab is active. Layer-shell has no movable top-level role. */
int rune_overlay_drag_begin(RuneLinuxOverlay *);
int rune_overlay_drag_update(RuneLinuxOverlay *);
void rune_overlay_drag_end(RuneLinuxOverlay *);
void rune_overlay_resize_in_place(RuneLinuxOverlay *, int width, int height);
int rune_overlay_sdl_output(uint32_t window_id);
/* Pointer in current-monitor logical points on X11/XWayland; 0 when unknown or elsewhere. */
int rune_overlay_pointer_local(RuneLinuxOverlay *, double *x, double *y);
int rune_overlay_pointer_projected(RuneLinuxOverlay *, double *x, double *y);
int rune_overlay_supports_outside(RuneLinuxOverlay *);
int rune_overlay_outside_create(RuneLinuxOverlay *, const char *name_space, int monitor_index);
int rune_overlay_outside_map(RuneLinuxOverlay *, const RuneOverlayRect *rects, int count);
void rune_overlay_outside_destroy(RuneLinuxOverlay *);
int rune_overlay_outside_create_output(RuneLinuxOverlay *, const char *name_space, int monitor_index, int layer, int zone);
void rune_overlay_outside_place_output(RuneLinuxOverlay *, int monitor_index, int layer, int zone);
int rune_overlay_outside_map_output(RuneLinuxOverlay *, int monitor_index, const RuneOverlayRect *rects, int count);
void rune_overlay_outside_destroy_output(RuneLinuxOverlay *, int monitor_index);
void rune_overlay_observe_regions(RuneLinuxOverlay *, int enabled);
void rune_overlay_level(RuneLinuxOverlay *, int level);
void rune_overlay_input(RuneLinuxOverlay *, int all, const RuneOverlayRect *, int count);
/* Physical X Shape rectangles. Returns nonzero only after server acknowledgement. */
int rune_overlay_x11_input(RuneLinuxOverlay *, int all, const RuneOverlayRect *, int count);
void rune_overlay_focus(RuneLinuxOverlay *);
void rune_overlay_show(RuneLinuxOverlay *, int show, double seconds);
void rune_overlay_redraw(RuneLinuxOverlay *);
void rune_overlay_schedule(RuneLinuxOverlay *, double delay);
void rune_overlay_schedule_gpu_poll(RuneLinuxOverlay *);
void rune_overlay_cursor(RuneLinuxOverlay *, const char *name);
void rune_overlay_image_cursor(RuneLinuxOverlay *, const uint8_t *rgba, int w, int h, int width, int height, int x, int y);
void rune_overlay_pump(void);

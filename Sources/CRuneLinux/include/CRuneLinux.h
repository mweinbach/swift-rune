#pragma once
#include <stdbool.h>
#include <stddef.h>
#include "RuneLinuxAudio.h"
#include "RuneLinuxDesktopSettings.h"
#include "RuneLinuxChrome.h"
#include "RuneLinuxCredentials.h"
#include "RuneLinuxSleepHold.h"
#include "RuneLinuxPower.h"
#include "RuneSessionLock.h"
#include <stdint.h>
#ifdef __GLIBC__
#include <malloc.h>
#endif

/* mallinfo2 is optional on older glibc. The returned mask distinguishes
 * native-size counters from wrapping 32-bit counters, or no usable ABI. */
typedef struct RuneHeapUsage { uint64_t arena; uint64_t mapped; } RuneHeapUsage;
uint64_t rune_linux_heap_counter_mask(void);
RuneHeapUsage rune_linux_heap_sample(void);
void *rune_linux_heap_allocate(uint64_t bytes);
void rune_linux_heap_release(void *ptr);
int rune_linux_heap_trim(void);

typedef struct RuneLinuxWindow RuneLinuxWindow;
#include "RuneLinuxMenu.h"
/* Optional output-membership watch on the SDL event thread. */
typedef struct RuneWaylandGeometry RuneWaylandGeometry;
RuneWaylandGeometry *rune_linux_geometry_watch(RuneLinuxWindow *host);
int32_t rune_linux_geometry_has_output(RuneWaylandGeometry *watch);
bool rune_linux_geometry_changed(RuneWaylandGeometry *watch);
void rune_linux_geometry_close(RuneWaylandGeometry *watch);

/* Process-wide adapter preference, applied to newly created EGL devices. */
void rune_gpu_set_power_preference(unsigned value);
int rune_gpu_compositor_device(unsigned *major_number, unsigned *minor_number);
int rune_gpu_x11_device(uint64_t *device_number);
typedef void (*RuneLinuxDisplayVisitor)(void *, uint32_t id, const char *name, int32_t x, int32_t y,
                                        uint32_t width, uint32_t height, double scale, int32_t primary);
int rune_linux_displays(void *context, RuneLinuxDisplayVisitor visit);
/* Referenced names and output IDs are valid only during the callback. */
typedef struct {
    uint32_t index, crtc, wayland_global;
    const uint32_t *outputs;
    int output_count;
    const char *name, *connector;
    int32_t x, y;
    uint32_t width, height;
    double scale;
    int primary;
    /* Raw output geometry from the private wl_output/xdg-output registry. */
    int32_t geometry_x, geometry_y, mode_width, mode_height, transform, integer_scale;
    int32_t logical_x, logical_y, logical_width, logical_height;
    int has_geometry, has_logical_position;
} RuneLinuxDisplay;
typedef void (*RuneLinuxNativeDisplayVisitor)(void *, const RuneLinuxDisplay *);
int rune_linux_native_displays(void *context, RuneLinuxNativeDisplayVisitor visit);
/* Writes four _NET_WORKAREA cardinals for the active workspace if present. */
int rune_linux_x11_work_area(uint32_t *xywh);
typedef struct {
    int width, height, minWidth, minHeight, maxWidth, maxHeight;
    bool resizable, borderless, alwaysOnTop, visible, maximized, fullScreen;
    bool floatOnOpen;
    uint32_t physicalWidth, physicalHeight;
} RuneLinuxWindowOptions;

typedef enum {
    RuneLinuxIgnored, RuneLinuxWake, RuneLinuxClose, RuneLinuxQuit,
    RuneLinuxExposed, RuneLinuxResized, RuneLinuxMoved, RuneLinuxFocus, RuneLinuxVisibility,
    RuneLinuxMotion, RuneLinuxButton, RuneLinuxLeave, RuneLinuxWheel, RuneLinuxKey,
    RuneLinuxText, RuneLinuxPreedit, RuneLinuxDropBegin, RuneLinuxDropFile, RuneLinuxDropEnd,
    RuneLinuxTouchDown, RuneLinuxTouchMove, RuneLinuxTouchUp, RuneLinuxTouchCancel, RuneLinuxDropText, RuneLinuxEnter,
    RuneLinuxSyncRequest, RuneLinuxSyncConfigure, RuneLinuxRelativeMotion, RuneLinuxDisplayChanged,
    RuneLinuxAppWake, RuneLinuxChromeChanged,
    RuneLinuxNotificationActivation // Wayland. text holds the optional activation token.
} RuneLinuxEventKind;

typedef struct {
    uint32_t messageType, wmProtocols, syncRequest;
    int32_t format;
    int64_t data[5];
} RuneLinuxX11Request;

typedef struct {
    RuneLinuxEventKind kind;
    uint32_t windowID;
    int64_t touchDevice, fingerID;
    float x, y, dx, dy;
    int code, scan, start, length;
    unsigned modifiers;
    bool active, repeated, nativeTouch;
    char *text;
    RuneLinuxX11Request resize;
    float touchPressure; /* SDL finger events only. wl_touch has no pressure axis. */
} RuneLinuxEvent;

/* Lock bits (`39ebfbf6f`): Caps Lock, Num Lock and Scroll Lock are active (toggled on). */
enum { RuneLinuxShift = 1, RuneLinuxControl = 2, RuneLinuxAlt = 4, RuneLinuxSuper = 8, RuneLinuxAltGr = 16,
       RuneLinuxCapsLock = 32, RuneLinuxNumLock = 64, RuneLinuxScrollLock = 128,
       RuneLinuxHyper = 256, RuneLinuxXkbMeta = 512 };

RuneLinuxWindow *rune_linux_open(const char *title, RuneLinuxWindowOptions options);
// CPU startup keeps the SDL window stable through the first GL swap.
// Rectangles have half-open physical [x0,y0,x1,y1] edges. Present returns
// 1 when sent, 0 while all Wayland buffers are busy and -1 on failure.
RuneLinuxWindow *rune_linux_open_cpu(const char *title, RuneLinuxWindowOptions options);
bool rune_linux_cpu_has_alpha(const RuneLinuxWindow *host);
bool rune_linux_cpu_explicit_sync(const RuneLinuxWindow *host);
int32_t rune_linux_cpu_present(RuneLinuxWindow *host, const uint8_t *pixels, int32_t width, int32_t height,
                               int32_t stride, const uint32_t *rects, uint32_t count, bool opaque);
// Poll for a failed asynchronous X11 transfer. Fence before skipping an idle frame.
bool rune_linux_cpu_repaint_owed(RuneLinuxWindow *host, bool wait);
void rune_linux_trim_cpu_frames(RuneLinuxWindow *host);
// Request the next animation wake just before the Wayland surface commit.
// X11 has no equivalent and returns false, selecting timer pacing.
bool rune_linux_cpu_request_frame(RuneLinuxWindow *host);
bool rune_linux_cpu_frame_pending(RuneLinuxWindow *host);
bool rune_linux_cpu_take_frame_wake(RuneLinuxWindow *host);
bool rune_linux_cpu_available(RuneLinuxWindow *host, int32_t width, int32_t height, bool opaque);

typedef struct RuneLinuxGPUPreparation RuneLinuxGPUPreparation;
// The worker owns the surfaceless context between prepare and warmed.
// The UI thread consumes the warmed result once, by taking or releasing it.
RuneLinuxGPUPreparation *rune_linux_prepare_gpu(RuneLinuxWindow *host, char *error, size_t capacity);
bool rune_linux_gpu_is_software(const RuneLinuxGPUPreparation *gpu);
void rune_linux_gpu_warmed(RuneLinuxGPUPreparation *gpu);
void rune_linux_gpu_release(RuneLinuxGPUPreparation *gpu);
void *rune_linux_gpu_proc(const char *name);
bool rune_linux_take_gpu(RuneLinuxWindow *host, RuneLinuxGPUPreparation *gpu, bool vsync,
                         char *error, size_t capacity);
bool rune_linux_revive_cpu(RuneLinuxWindow *host);

void rune_linux_set_altgr_resolver(int (*resolve)(uint32_t window_id));
int rune_linux_collecting_native_input(void);
uint32_t rune_linux_group_begin(void);
void rune_linux_group_end(void);
const char *rune_linux_error(void);
/* Query while SDL still owns the window and its Wayland display. */
int rune_linux_display_error(RuneLinuxWindow *host, char *message, size_t capacity);
// Borrow both objects from the same SDL toplevel. Never retain or close them.
typedef struct {
    void *display, *surface;
    unsigned long xid;
    int32_t screen;
} RuneLinuxNativeHandles;
#include "RuneLinuxNativeView.h"
int rune_linux_native_handles(RuneLinuxWindow *host, RuneLinuxNativeHandles *out);
void rune_linux_close(RuneLinuxWindow *host);
void *rune_linux_gl_proc(const char *name);
bool rune_linux_make_current(RuneLinuxWindow *host);
// Give up a hidden window's direct context. SDL retains the native window.
void rune_linux_release_gl(RuneLinuxWindow *host);
// Replace a lost direct SDL context without replacing the window, visual,
// event queue or native handle. CPU-first windows use rune_linux_take_gpu.
bool rune_linux_recreate_gl(RuneLinuxWindow *host, bool vsync);

void rune_linux_register_gl_reset(void (*reset)(void));
bool rune_linux_present(RuneLinuxWindow *host);
// Float-on-open keeps fixed size hints through the first mapping commit.
// Restore the requested limits at the following compositor-authorized paint.
bool rune_linux_float_ready(RuneLinuxWindow *host);
bool rune_linux_float_paint(RuneLinuxWindow *host);
bool rune_linux_present_paced(const RuneLinuxWindow *host);
void rune_linux_set_vsync(RuneLinuxWindow *host, bool enabled);
void rune_linux_resize_ack(RuneLinuxWindow *host, int32_t hi, uint32_t lo);
bool rune_linux_is_x11(void);
bool rune_linux_is_wayland(void);
// Bounded XSETTINGS or RESOURCE_MANAGER value for this window's screen. Caller frees.
uint8_t *rune_linux_xft_property(RuneLinuxWindow *host, bool settings, size_t *size);
int32_t rune_linux_refresh_hz(RuneLinuxWindow *host);
uint32_t rune_linux_id(RuneLinuxWindow *host);
bool rune_linux_drag_target_visible(RuneLinuxWindow *host);
// A shown, non-minimized window can present even if it passes through input.
bool rune_linux_is_shown(RuneLinuxWindow *host);
bool rune_linux_is_minimized(RuneLinuxWindow *host);
int rune_linux_query_minimized(uint32_t xid);
typedef struct RuneDesktopMouseWatch RuneDesktopMouseWatch;
// The private reader invokes sample. Forward work to the event loop and
// unsubscribe there, because unobserve joins the reader before returning.
typedef void (*RuneLinuxDesktopPointerSample)(void *context, int32_t x, int32_t y, int kind, uint32_t detail);
RuneDesktopMouseWatch *rune_linux_observe_desktop_pointer(void *context, RuneLinuxDesktopPointerSample sample);
void rune_linux_unobserve_desktop_pointer(RuneDesktopMouseWatch *watch);
bool rune_linux_drag_target_topmost(RuneLinuxWindow *host);
uint32_t rune_linux_wake_type(RuneLinuxWindow *host);
void rune_linux_wake(uint32_t id, uint32_t type);
bool rune_linux_app_wake(uint32_t id, uint32_t type);
void rune_linux_relative_motion(uint32_t id, uint32_t type, double dx, double dy, int logical);
int rune_linux_x11_pointer_position(RuneLinuxWindow *host, double x, double y);
int rune_linux_x11_drop_point(RuneLinuxWindow *host, float *x, float *y);
int rune_linux_x11_pointer_grab(RuneLinuxWindow *host, int mode);
int rune_linux_x11_raw_motion(RuneLinuxWindow *host, int wanted);
void rune_linux_native_touch(uint32_t window_id, uint32_t seat, int32_t finger, int32_t phase, double x, double y);
void rune_linux_set_native_touch_resolver(int (*resolve)(uint32_t window_id));
void rune_linux_size(RuneLinuxWindow *host, int *w, int *h, int *pixelW, int *pixelH);
typedef struct {
    int32_t x, y, content_x, content_y, maximized, minimized, fullscreen, display_x, display_y;
    uint32_t width, height, display_width, display_height;
    double scale;
} RuneLinuxPlacement;
// X11 exposes global physical coordinates. Wayland's xdg-shell does not.
int rune_linux_placement(RuneLinuxWindow *host, RuneLinuxPlacement *out);
int rune_linux_frame_geometry(RuneLinuxWindow *host, RuneLinuxPlacement *out,
                              uint32_t *outer_width, uint32_t *outer_height);
int rune_linux_content_origin(RuneLinuxWindow *host, int32_t *x, int32_t *y, int32_t *primary_x, int32_t *primary_y);
int rune_linux_click_through(RuneLinuxWindow *host, int on);
int rune_linux_zero_opacity(RuneLinuxWindow *host, int zero);
// False if an alpha channel is unavailable on this native surface.
bool rune_linux_surface_transparent(RuneLinuxWindow *host, bool transparent);
// Bottom arc of the active Wayland client frame in logical window points.
float rune_linux_content_corner_radius(RuneLinuxWindow *host);

// One owner per live Wayland surface. Close before the SDL window is destroyed.
typedef struct RuneLinuxBackdrop RuneLinuxBackdrop;
struct wl_region;
RuneLinuxBackdrop *rune_linux_backdrop_open(RuneLinuxWindow *host);
// Borrow the GTK layer's own display and current role surface. Must close
// before the layer is unmapped. The callback only schedules another draw.
RuneLinuxBackdrop *rune_linux_backdrop_open_surface(void *display, void *surface, void *context,
                                                    void (*redraw)(void *));
void rune_linux_backdrop_close(RuneLinuxBackdrop *backdrop);
/* Overlay registries span consecutive roles on a single GDK connection.
 * The display predicate must not dereference a disconnected display. */
void rune_linux_backdrop_end_overlays(int (*display_open)(void *));
// 0 unsupported, 1 ext without blur, 2 ext with blur, 3 KDE.
int32_t rune_linux_backdrop_protocol(const RuneLinuxBackdrop *backdrop);
struct wl_region *rune_linux_backdrop_region(RuneLinuxBackdrop *backdrop);
void rune_linux_backdrop_add(struct wl_region *region, int32_t x, int32_t y, int32_t w, int32_t h);
void rune_linux_backdrop_release_region(struct wl_region *region);
bool rune_linux_backdrop_ext_create(RuneLinuxBackdrop *backdrop);
void rune_linux_backdrop_ext_set(RuneLinuxBackdrop *backdrop, struct wl_region *region);
void rune_linux_backdrop_ext_destroy(RuneLinuxBackdrop *backdrop);
bool rune_linux_backdrop_kde_create(RuneLinuxBackdrop *backdrop);
void rune_linux_backdrop_kde_set(RuneLinuxBackdrop *backdrop, struct wl_region *region);
void rune_linux_backdrop_kde_commit(RuneLinuxBackdrop *backdrop);
void rune_linux_backdrop_kde_unset(RuneLinuxBackdrop *backdrop);
void rune_linux_backdrop_kde_release(RuneLinuxBackdrop *backdrop);
/* SDL copies this 256x256 RGBA icon into the native window properties. */
void rune_linux_set_app_icon(RuneLinuxWindow *host, const uint8_t *rgba);
void rune_linux_set_title(RuneLinuxWindow *host, const char *title);
/* Stores a per-window copy for X11 WM_CLASS and each new Wayland shell role. */
void rune_linux_set_app_id(RuneLinuxWindow *host, const char *app_id);
void rune_linux_set_size(RuneLinuxWindow *host, int w, int h);
// WM_NORMAL_HINTS on X11. A zero numerator or denominator clears PAspect.
void rune_linux_set_aspect_ratio(RuneLinuxWindow *host, int numerator, int denominator);
void rune_linux_set_size_limits(RuneLinuxWindow *host, int min_w, int min_h, int max_w, int max_h);
int rune_linux_desktop_pointer(int *x, int *y);
// A producer may snapshot the desktop pointer before asking the UI thread
// to place a window. No SDL calls are made on that thread.
int rune_linux_sample_placement_pointer(int32_t *x, int32_t *y);
void rune_linux_set_position(RuneLinuxWindow *host, int x, int y);
void rune_linux_center(RuneLinuxWindow *host);
void rune_linux_show(RuneLinuxWindow *host);
void rune_linux_hide(RuneLinuxWindow *host);
void rune_linux_focus(RuneLinuxWindow *host);
bool rune_linux_focus_shown(RuneLinuxWindow *host);
void rune_linux_activate(RuneLinuxWindow *host, const char *activation_token);
void rune_linux_restore_if_minimized(RuneLinuxWindow *host);
void rune_linux_minimize(RuneLinuxWindow *host);
void rune_linux_topmost(RuneLinuxWindow *host, bool on);
void rune_linux_flash(RuneLinuxWindow *host, bool on);
void rune_linux_set_ime_rect(int x, int y, int w, int h);
bool rune_linux_clear_ime(uint32_t owner);
void rune_linux_free(void *data);
// Returns 1 for an event, 0 for timeout, or -1 on a wait failure.
// The caller owns event->text and releases it with rune_linux_free.
// While apps hold display queue watches, return to the caller on a
// Wayland read even if SDL did not emit a window event.
bool rune_linux_display_wake_on_read(bool enabled);
int rune_linux_next_event(int timeoutMs, RuneLinuxEvent *event);

void rune_linux_origin(RuneLinuxWindow *host, int *x, int *y);
void rune_linux_toggle_maximized(RuneLinuxWindow *host);
int32_t rune_linux_window_mode(RuneLinuxWindow *host);
void rune_linux_toggle_fullscreen(RuneLinuxWindow *host);
bool rune_linux_has_mouse(RuneLinuxWindow *host);
enum {
    RuneLinuxCursorDefault, RuneLinuxCursorHand, RuneLinuxCursorText, RuneLinuxCursorNo,
    RuneLinuxCursorMove, RuneLinuxCursorColumn, RuneLinuxCursorRow, RuneLinuxCursorCross,
    RuneLinuxCursorHidden, RuneLinuxCursorNWSE, RuneLinuxCursorNESW,
    RuneLinuxCursorProgress, RuneLinuxCursorWait
};
void *rune_linux_set_cursor(int kind);
void *rune_linux_set_image_cursor(const uint8_t *rgba, int w, int h, int sizeW, int sizeH, int hx, int hy);
void rune_linux_free_cursor(void *cursor);

typedef struct RuneLinuxAppearance RuneLinuxAppearance;
typedef struct {
    // -1 means unknown. Dark/light are represented by 1/0 respectively.
    int dark, reducedMotion, increasedContrast;
    bool hasAccent;
    double red, green, blue;
    double textScale;
    int reducedTransparency, cursorBlink, overlayScrolling;
    int64_t cursorBlinkTime, doubleClickTime;
    // Owned by the appearance observer until the next take or close.
    const char *buttonLayout;
    int layoutSource; // 1 = fallback, 2 = GNOME portal, 3 = XDG placement
    int hourCycle; // 12, 24 or -1 for no desktop preference
} RuneLinuxPreferences;
RuneLinuxAppearance *rune_linux_appearance_open(void);
bool rune_linux_appearance_take(RuneLinuxAppearance *state, RuneLinuxPreferences *result);
enum {
    RUNE_SETTING_SCHEME = 1u, RUNE_SETTING_MOTION = 2u, RUNE_SETTING_TRANSPARENCY = 4u,
    RUNE_SETTING_DOUBLE_CLICK = 8u, RUNE_SETTING_BLINK_TIME = 16u, RUNE_SETTING_CLOCK = 32u
};
unsigned rune_linux_appearance_sources(const RuneLinuxAppearance *state);
// The first portal request completed or the desktop has no settings service.
bool rune_linux_appearance_ready(const RuneLinuxAppearance *state);
void rune_linux_appearance_refresh(RuneLinuxAppearance *state);
void rune_linux_appearance_close(RuneLinuxAppearance *state);

// Pre-map transient parent + modal hints (upstream 5c98fb07e). `kind`: 1 Wayland xdg_foreign handle
// (`handle`), 2 X11 XID (`xid`), 3 another Rune window (`parent`). Returns TransientOutcome::to_raw:
// 0 pending (a Wayland toplevel that SDL creates on show; call again after showing), 1 applied,
// 2 parent gone, 3 unsupported. X11 applies to the still-hidden window and syncs before the map.
int32_t rune_linux_transient_attach(RuneLinuxWindow *host, int32_t kind, const char *handle, uint32_t xid,
                                    RuneLinuxWindow *parent, bool modal);
int32_t rune_linux_transient_outcome(RuneLinuxWindow *host);
// Destroys the window's xdg_dialog_v1 / zxdg_imported_v2 proxies; call before rune_linux_close.
void rune_linux_transient_release(RuneLinuxWindow *host);
// Disarm local guards before the backend disconnects. Shutdown drops cached
// managers before SDL closes the last display and permits a subsequent run.
void rune_linux_transient_mark_display_dead(RuneLinuxWindow *host);
void rune_linux_transient_shutdown(void);

#include "RuneLinuxOverlay.h"
#include "RuneLinuxPresentation.h"
#include "RuneLinuxActivationToken.h"
#include "RuneLinuxApplicationBus.h"
#include "RuneLinuxFlash.h"
#include "RuneLinuxWayland.h"

#include "RuneLinuxPopup.h"

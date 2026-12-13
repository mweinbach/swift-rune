#ifndef C_RUNE_WIN32_H
#define C_RUNE_WIN32_H

#include <stdint.h>
#include "RuneAccessibility.h"
#include "RuneNativeView.h"
#include "RuneMenus.h"
#include "RuneSingleInstance.h"
#include "RuneInspectPipe.h"
#include "RuneSharedTexture.h"
#include "RuneWinVideoLayer.h"
#include "RuneWinAcrylic.h"
#include "RuneDecodedPlanes.h"
#include "RuneGLCompletion.h"
#include "RuneWinShellItems.h"
#include "RuneWinCredentials.h"
#include "RuneWinPopup.h"
#include "RuneWinGroupWake.h"
#include "RuneWinPower.h"
#include "RuneWinOverlay.h"
#include "RuneWinPresentation.h"
#include "RuneWinInputPane.h"
#include "RuneWinTaskDialog.h"
#include "RuneDragSource.h"
#include "RuneDropOffer.h"

#ifdef __cplusplus
extern "C" {
#endif
void rune_gpu_set_power_preference(unsigned value);
uint32_t rune_win_register_url_scheme(const char *scheme);
int32_t rune_win_running_under_wine(void);
// A synchronous snapshot limited to this process. Names are borrowed only
// for the duration of each callback.
typedef void (*RuneWinThreadVisitor)(void *context, const uint16_t *name, int32_t priority);
void rune_win_visit_threads(void *context, RuneWinThreadVisitor visitor);
typedef int32_t (*RuneWinThreadMatch)(void *context, const uint16_t *name);
uint32_t rune_win_raise_threads(void *context, RuneWinThreadMatch named, int32_t minimum);
void rune_win_unidle_d3d_threads_soon(void);
uint32_t rune_win_prepare_thread_exit(void);

typedef struct RuneWinWindow RuneWinWindow;

// Created and destroyed on the UI thread. Exactly one hidden top-level
// window receives time broadcasts for the desktop group and its overlays.
typedef struct RuneWinClock RuneWinClock;
typedef void (*RuneWinClockChange)(void *context, int32_t kind);
enum { RuneClockZone = 1, RuneClockSignificant = 2, RuneClockAdjusted = 3 };
RuneWinClock *rune_win_clock_create(void *context, RuneWinClockChange change);
void rune_win_clock_destroy(RuneWinClock *clock);

// The callback only advances the input state machine. The Swift host
// dispatches the resulting gestures on its next frame, outside COM.
typedef enum {
    RUNE_WIN_DM_CONTACT = 1, RUNE_WIN_DM_STATUS, RUNE_WIN_DM_INTERACTION, RUNE_WIN_DM_TRANSFORM
} RuneWinTouchpadKind;
#define RUNE_WIN_DM_WAKE 1
#define RUNE_WIN_DM_RESET 2
typedef int32_t (*RuneWinTouchpadNotify)(void *context, RuneWinTouchpadKind kind, int32_t current,
                                         int32_t previous, const float *matrix);
int32_t rune_win_touchpad_install(RuneWinWindow *window, void *context, RuneWinTouchpadNotify notify);
uint32_t rune_win_touchpad_poll(RuneWinWindow *window, int32_t cancel);
void rune_win_touchpad_close(RuneWinWindow *window);

// Custom frame samples use 0 for idle and 1, 2, 3 for minimize, maximize, close.
typedef struct {
    int32_t button, pressed, over, maximized, minimizable, maximizable, hidden;
} RuneWinCaption;
int32_t rune_win_caption(RuneWinWindow *window, float height, int32_t mirrored, RuneWinCaption *out);
int32_t rune_win_caption_controls(RuneWinWindow *window, float height, int32_t mirrored, int32_t controls, RuneWinCaption *out);
// Committed hit order, front to back, in window points. A non-drag hit
// masks a caption region below it. The window owns its copy until replaced.
typedef struct {
    float left, top, right, bottom;
    int32_t drag;
} RuneWinDragHit;
int32_t rune_win_set_drag_hits(RuneWinWindow *window, const RuneWinDragHit *hits, size_t count);
int32_t rune_win_has_window_menu(RuneWinWindow *window);
int32_t rune_win_caption_menu(RuneWinWindow *window, int32_t keyboard, int32_t client_x, int32_t client_y);
// Calling thread CPU time from calibrated cycle counts, or a negative value if unavailable.
double rune_win_thread_cpu_ms(void);
// Frame scopes keep raw cycles while the sampler calibrates without blocking.
int32_t rune_win_thread_cpu_mark(uint64_t *cycles);
double rune_win_raw_cpu_ns(uint64_t cycles);
uint32_t rune_win_frame_profile_flags(void);
void rune_win_set_frame_profile_flags(uint32_t flags);
// With RUNE_BOOT_PROFILE=1, timestamps are milliseconds since process creation.
// End records a phase on stderr and returns its end timestamp. Disabled returns -1.
double rune_win_boot_clock(void);
double rune_win_boot_end(const char *phase, double start_ms);
typedef void (*RuneWinDisplayVisitor)(void *, uint64_t id, const char *name, int32_t x, int32_t y,
                                      uint32_t width, uint32_t height, double scale, int32_t primary);
int rune_win_displays(void *context, RuneWinDisplayVisitor visit);
int rune_win_monitor_work_area(uint64_t monitor, RuneWinPopupWorkArea *area);

typedef struct {
    double scale;
    double refresh_hz;
    double ppi;
    /* 0 = unknown, 1 = flat/none, 2 = rgb, 3 = bgr */
    int32_t pixel_geometry;
    /* 0, 90, 180, 270 */
    uint16_t rotation_degrees;
    /* -1 = unknown, 0 = false, 1 = true */
    int32_t is_built_in;
    int32_t supports_wide_color;
    int32_t hdr_enabled;
    int32_t cleartype_enabled;
    /* <= 0 means unavailable */
    float text_gamma;
    /* < 0 means unavailable */
    float enhanced_contrast;
    /* <= 0 means unavailable */
    float min_luminance_nits;
    float max_luminance_nits;
    char friendly_name[128];
} RuneWinDisplayRenderingInfo;

// DWrite geometry for the monitor or the system default (zero). Returns -1 on failure.
int32_t rune_win_text_pixel_geometry(uintptr_t monitor);
int32_t rune_win_display_rendering_info_for_monitor(uint64_t monitor, RuneWinDisplayRenderingInfo *out);
int32_t rune_win_display_rendering_info(RuneWinWindow *window, RuneWinDisplayRenderingInfo *out);
// Non-device probe. 1 hardware, 0 software only, -1 unavailable.
int32_t rune_win_dxgi_has_hardware_adapter(void);
void rune_win_direct_warp_hwnd(RuneWinWindow *window, int32_t direct);
// Borrowed from the candidate WGL context on the calling thread.
const char *rune_win_current_gl_renderer(void);

typedef enum {
    RUNE_WIN_FRAME, RUNE_WIN_SIZE, RUNE_WIN_MOVE, RUNE_WIN_DOWN, RUNE_WIN_UP,
    RUNE_WIN_LEAVE, RUNE_WIN_CAPTURE_LOST, RUNE_WIN_WHEEL, RUNE_WIN_KEY_DOWN,
    RUNE_WIN_KEY_UP, RUNE_WIN_CHAR, RUNE_WIN_IME_PREEDIT, RUNE_WIN_IME_COMMIT,
    RUNE_WIN_FOCUS, RUNE_WIN_VISIBILITY, RUNE_WIN_SETTINGS, RUNE_WIN_CLOSE,
    RUNE_WIN_DROP_FILE, RUNE_WIN_DROP_END, RUNE_WIN_DROP_ENTER, RUNE_WIN_DROP_OVER, RUNE_WIN_DROP_LEAVE, RUNE_WIN_WAKE,
    RUNE_WIN_OVERLAY_POINTER, RUNE_WIN_OVERLAY_HIT, RUNE_WIN_OVERLAY_DUE,
    RUNE_WIN_TASKBAR_CREATED, RUNE_WIN_SESSION_LOCK, RUNE_WIN_POSITION,
    RUNE_WIN_REST_TIMER, RUNE_WIN_TRIM_GPU, RUNE_WIN_READY_WITHOUT_FRAME,
    RUNE_WIN_TOUCH_DOWN, RUNE_WIN_TOUCH_MOVE, RUNE_WIN_TOUCH_UP, RUNE_WIN_TOUCH_CANCEL,
    RUNE_WIN_DISPLAY_CHANGE, RUNE_WIN_NONCLIENT_PRESS, RUNE_WIN_PEN_HOVER,
    RUNE_WIN_PRESENTATION_TIMER,
    RUNE_WIN_RESIZE_ENTER, RUNE_WIN_RESIZE_EXIT, RUNE_WIN_RESIZE_TIMER, RUNE_WIN_MODAL_TICK,
    RUNE_WIN_IME_ENABLED, RUNE_WIN_IME_DISABLED, RUNE_WIN_SLOT_TIMEOUT, RUNE_WIN_RELATIVE_MOTION,
    RUNE_WIN_REST_WAKE, RUNE_WIN_CPU_REPLAY, RUNE_WIN_SESSION_CHANGE
} RuneWinEventKind;

typedef enum {
    RUNE_WIN_SYNC_ENABLE, RUNE_WIN_SYNC_ELIGIBLE, RUNE_WIN_SYNC_BEGIN, RUNE_WIN_SYNC_ACTIVE,
    RUNE_WIN_SYNC_DETACH, RUNE_WIN_SYNC_EXIT, RUNE_WIN_SYNC_ATTACH, RUNE_WIN_SYNC_RELEASE
} RuneWinResizeCommand;
int32_t rune_win_resize_sync(RuneWinWindow *window, RuneWinResizeCommand command);
int32_t rune_win_modal_timer(RuneWinWindow *window, int32_t milliseconds);
int32_t rune_win_resize_timer(RuneWinWindow *window, int32_t milliseconds);
int32_t rune_win_composition_frame(uint64_t *frame);

/* Borrowed for the duration of a single IME callback. Clause boundaries
   count UTF-16 units. IMM reconversion offsets are measured in bytes. */
typedef struct {
    const uint32_t *clauses;
    const uint8_t *attributes;
    uint32_t clause_count, attribute_count;
    uint32_t confirmed, offset_bytes, length_units;
} RuneWinImeData;

typedef struct {
    RuneWinEventKind kind;
    uint32_t dpi, value, mods, scan, count, layout_char, shortcut_char;
    int32_t x, y, horizontal, repeated, system_key, activating;
    float ticks;
    const uint16_t *text;
    uint32_t length;
    /* Sample validity follows POINTER_[PEN|TOUCH]_INFO masks. Kept in
       physical pixels for conversion at the receiving view's input scale. */
    uint32_t pen, pointer_mask, pen_flags, pressure, rotation;
    int32_t tilt_x, tilt_y, contact_width, contact_height;
    const RuneWinDropOffer *drop;
    /* Only set on a managed FRAME where making the original context current failed. */
    int32_t gpu_lost;
    const RuneWinImeData *ime;
} RuneWinEvent;

typedef struct {
    int32_t max_touches, slate_mode, mouse_present;
    uint32_t digitizer;
} RuneWinTouchMetrics;
RuneWinTouchMetrics rune_win_touch_metrics(void);

// All callbacks run synchronously on the thread that owns the window. FRAME returns
// milliseconds until its next redraw (-1 for idle, -2 to leave the loop). CLOSE returns
// whether to close. Key and composition callbacks return whether Rune consumed the message.
typedef int32_t (*RuneWinDispatch)(void *, const RuneWinEvent *);

RuneWinWindow *rune_win_create(const uint16_t *title, int32_t width, int32_t height,
                               int32_t min_width, int32_t min_height, int32_t dark,
                               char *error, int32_t error_capacity);
// Opaque windows retain their CPU frame on the parent HWND throughout GPU preparation.
RuneWinWindow *rune_win_create_cpu(const uint16_t *title, int32_t width, int32_t height,
                                   int32_t min_width, int32_t min_height, int32_t dark,
                                   char *error, int32_t error_capacity);
int32_t rune_win_cpu_present(RuneWinWindow *window, const uint8_t *pixels, int32_t width,
                             int32_t height, int32_t stride_bytes, const int32_t *rects,
                             int32_t count, int32_t full);
// Damage uses LTRB edges. Optional scroll contains src x/y, dst x/y,
// width and height, followed by freshly painted upload strips. All data is
// copied before return. Only a dirty, steady-state present can run off-thread.
// Result is -1 on retryable failure, 0 on unavailable backing, 1 for
// synchronous copy, 2 for queued copy, and 3 for an unchanged front.
int32_t rune_win_cpu_submit(RuneWinWindow *window, const uint8_t *pixels, size_t length,
                            int32_t width, int32_t height, int32_t stride_bytes,
                            const int32_t *damage, int32_t count, int32_t full,
                            const int32_t *scroll, const int32_t *uploads, int32_t upload_count,
                            int32_t allow_async);
// In addition to the session cover, account for hidden, minimized and
// DWM-cloaked HWNDs when crediting a CPU draw to the idle state machine.
int32_t rune_win_cpu_uncovered(RuneWinWindow *window);
int32_t rune_win_cpu_paint_owed(RuneWinWindow *window);
/* A nonpositive delay cancels a scheduled redraw. */
int32_t rune_win_cpu_pace(RuneWinWindow *window, int32_t delay_us);
typedef struct {
    uint32_t width, height;
    int32_t minimized, handover_valid;
    int32_t visual, transparent, topmost, desired_topmost, warp;
    uint64_t generation;
} RuneWinSurfaceCheck;
RuneWinSurfaceCheck rune_win_check_surface(RuneWinWindow *window);
void rune_win_invalidate_visual(RuneWinWindow *window, int32_t prefer_hwnd);
int32_t rune_win_rebinding_visual(RuneWinWindow *window);
// prepare runs with the candidate context current. The worker owns one reference to
// context and calls release once, including when a job cannot start or is canceled.
typedef int32_t (*RuneWinGPUPrepare)(void *context);
typedef void (*RuneWinGPURelease)(void *context);
void rune_win_gpu_start(RuneWinWindow *window, int32_t urgent, void *context,
                        RuneWinGPUPrepare prepare, RuneWinGPURelease release);
void rune_win_gpu_raise(RuneWinWindow *window);
// 0 absent/building, 1 ready for make_current, -1 failed. Window-thread calls only.
int32_t rune_win_gpu_state(RuneWinWindow *window);
// Release or abandon the Swift renderer before dropping the native context.
void rune_win_gpu_abandon(RuneWinWindow *window);
void *rune_win_hwnd(RuneWinWindow *window);
int rune_win_query_minimized(uintptr_t raw);
int32_t rune_win_drag_target_visible(RuneWinWindow *window);
uint64_t rune_win_drag_top_window_at(int32_t x, int32_t y);
int32_t rune_win_refresh_hz(RuneWinWindow *window);
typedef struct RuneWinDisplayTiming {
    int64_t now, frequency;
    uint64_t vblank, period;
    uint32_t numerator, denominator;
} RuneWinDisplayTiming;
int32_t rune_win_display_timing(RuneWinDisplayTiming *out);
int32_t rune_win_is_covered(RuneWinWindow *window);
int32_t rune_win_low_memory(void);
void rune_win_exit(RuneWinWindow *window);
void *rune_win_gl_proc(const char *name);
int32_t rune_win_make_current(RuneWinWindow *window);
/* A managed session can replace a failed direct WGL context outside a
 * drawable lifetime. Plain C and overlay clients retain fail-fast dispatch. */
void rune_win_manage_context_loss(RuneWinWindow *window);
// End the worker and release the surface while keeping the hidden HWND.
void rune_win_release_gl(RuneWinWindow *window);
/* Retire composition surfaces while retaining this window's compiled GL programs. */
void rune_win_park_gl(RuneWinWindow *window);
int32_t rune_win_recreate_gl(RuneWinWindow *window, char *error, int32_t capacity);
void rune_win_rest_timer(RuneWinWindow *window, int32_t delay_ms);
int32_t rune_win_has_redraw(const RuneWinWindow *window);
void rune_win_rest_wake(RuneWinWindow *window, int32_t delay_ms);
void rune_win_presentation_timer(RuneWinWindow *window, int32_t delay_ms);
uint64_t rune_win_dxgi_epoch(RuneWinWindow *window);
int32_t rune_win_present_count(RuneWinWindow *window, uint32_t *count);
int32_t rune_win_frame_statistics(RuneWinWindow *window, RuneWinFrameStatistics *out);
void rune_win_trim_gpu(RuneWinWindow *window, int32_t all);
int32_t rune_win_running(RuneWinWindow *window);
uint32_t rune_win_thread(void);
void rune_win_wake_thread(uint32_t thread);
typedef struct {
    int32_t max_width, max_height;
    int32_t borderless, resizable, minimizable, closable, maximized, fullscreen;
    int32_t no_activate, tool_window, skip_taskbar;
    int32_t capture_exclusion; /* 0 inherits, 1 excludes, -1 clears */
} RuneWinOptions;
void rune_win_configure(RuneWinWindow *window, RuneWinOptions options);
int32_t rune_win_window_mode(RuneWinWindow *window);
void rune_win_toggle_fullscreen(RuneWinWindow *window);
void rune_win_start(RuneWinWindow *window, void *context, RuneWinDispatch dispatch, int32_t inactive, int32_t visible);
// For pumps that give each window a turn. Re-arm frames requested during paint and
// service an uncovered window after its first paint request has waited 16 ms.
void rune_win_enable_redraw_turns(RuneWinWindow *window);
int32_t rune_win_end_redraw_turn(RuneWinWindow *window, int32_t uncovered);
int32_t rune_win_pump(void);
// Dispatch a queued message first. Return RUNE_WIN_PUMP_IDLE instead of blocking when idle work is owed.
#define RUNE_WIN_PUMP_IDLE 2
int32_t rune_win_pump_or_idle(int32_t idle_work_owed);
int32_t rune_win_turn_timer(void);
int32_t rune_win_pump_turn(int32_t idle_work_owed, int32_t *painted);
int32_t rune_win_runtime_idle(void);
int32_t rune_win_input_waiting(void);
int32_t rune_win_startup_may_run(int32_t dispatched_paint);
int32_t rune_win_screen_reader(void);
void rune_win_defer_startup_hooks(RuneWinWindow *window);
void rune_win_install_session_lock(RuneWinWindow *window);
// 1 installed, 0 registration failed, -1 no WTS exports, -2 no window.
int32_t rune_win_session_lock_result(RuneWinWindow *window);
void rune_win_request_close(RuneWinWindow *window);
void rune_win_topmost(RuneWinWindow *window, int32_t on);
void rune_win_center(RuneWinWindow *window);
void rune_win_request_attention(RuneWinWindow *window, uint32_t flags, uint32_t count);
void rune_win_flash(RuneWinWindow *window, int32_t on);
int rune_win_set_skip_taskbar(void *hwnd, int32_t skip);
typedef struct RuneTaskbarWorker RuneTaskbarWorker;
RuneTaskbarWorker *rune_win_taskbar_open(void);
int rune_win_taskbar_apply(RuneTaskbarWorker *worker, void *hwnd, int32_t send_progress, int32_t progress,
                           int32_t send_badge, uint32_t badge, const uint16_t *description);
void rune_win_taskbar_close(RuneTaskbarWorker *worker);
int rune_win_taskbar(void *hwnd, int32_t progress, uint32_t badge, const uint16_t *description);
int32_t rune_win_run(RuneWinWindow *window, void *context, RuneWinDispatch dispatch, int32_t inactive);
#define RUNE_WIN_CONTINUE_MOTION (-3)
#define RUNE_WIN_SKIP_POINTER_REDRAW (-4)
#define RUNE_WIN_DRAW_TIMER 1
#define RUNE_WIN_DRAW_APP 2
/* One means ready, zero defers until a future WM_PAINT. A negative result on a
   CPU-first window requests a return to its GDI surface after GPU failure. */
int32_t rune_win_take_frame_slot(RuneWinWindow *window);
// Returns the same slot result. configuration separately receives S_FALSE
// for no attempt, S_OK on success, or the HRESULT of a refused resize.
int32_t rune_win_take_frame_slot_configuring(RuneWinWindow *window, int32_t *configuration);
/* Stable reason string for a driver that must never use partial updates, otherwise NULL. */
const char *rune_win_whole_frames_reason(RuneWinWindow *window);
int32_t rune_win_present_paced(RuneWinWindow *window);
void rune_win_set_vsync(RuneWinWindow *window, int32_t enabled);
int32_t rune_win_copy_buffers(RuneWinWindow *window, int width, int height);
int32_t rune_win_swap_damage_copy(RuneWinWindow *window, int width, int height, const int32_t *rects, int count,
                                  const int32_t *copies, int copy_count);
int32_t rune_win_swap_damage(RuneWinWindow *window, int width, int height, const int32_t *rects, int count);
int32_t rune_win_swap(RuneWinWindow *window);
void rune_win_destroy(RuneWinWindow *window);
void rune_win_wake(RuneWinWindow *window);
typedef struct {
    int32_t dark, reduced_motion, high_contrast, overlay_scrollbars;
    uint32_t double_click_ms, accent, window, text, highlight, highlight_text, disabled, button, button_text, link;
} RuneWinPreferences;
RuneWinPreferences rune_win_preferences(void);
double rune_win_text_scale(void);
typedef struct {
    uintptr_t cookie;
    int anchored;
    int appcore, ui; // 0 = missing, 1 = held, 2 = pinned
} RuneWinRTAnchor;
RuneWinRTAnchor rune_win_anchor_report(void);
double rune_win_ui_text_scale(void);
int rune_win_ui_colors(uint32_t *light, uint32_t *dark, uint32_t *selection, int *autoHide);
int rune_win_reduced_transparency(void);
void *rune_win_follow_settings(void *window);
void rune_win_unfollow_settings(void *context);
// Atomically replaces destination with source via MoveFileExW(MOVEFILE_REPLACE_EXISTING).
// Returns 0 on success or GetLastError() on failure.
uint32_t rune_win_prefs_lock(const uint16_t *path, int exclusive, void **lock);
void rune_win_prefs_unlock(void *lock);
uint32_t rune_win_replace_file(const uint16_t *source, const uint16_t *destination);
void rune_win_yield_or_sleep_ms(uint32_t ms);
void rune_win_dark_title(RuneWinWindow *window, int32_t dark);
/* Install 32x32 and 256x256 straight-alpha RGBA strikes, or an executable resource. */
void rune_win_set_app_icon(RuneWinWindow *window, uint16_t resource, const uint8_t *small, const uint8_t *big);
void rune_win_set_title(RuneWinWindow *window, const uint16_t *title);
void rune_win_show(RuneWinWindow *window, int32_t show);
void rune_win_minimize(RuneWinWindow *window);
void rune_win_focus(RuneWinWindow *window);
int32_t rune_win_focus_shown(RuneWinWindow *window);
void rune_win_place(RuneWinWindow *window, int32_t move, int32_t x, int32_t y,
                    int32_t resize, int32_t width, int32_t height);
void rune_win_place_frame(RuneWinWindow *window, int32_t move, int32_t x, int32_t y,
                          int32_t resize, double width, double height);
void rune_win_set_outer_frame(RuneWinWindow *window, int32_t x, int32_t y, int32_t width, int32_t height);
// WM_SIZING gives the window procedure a borrowed RECT. The adapter works
// on a private ltrb[4] copy. Limits and non-client extents are physical pixels.
typedef void (*RuneWinSizingAdjust)(int32_t *ltrb, uint32_t edge,
                                    int32_t chrome_width, int32_t chrome_height,
                                    float width, float height, int32_t min_width, int32_t min_height,
                                    int32_t max_width, int32_t max_height);
void rune_win_set_aspect_ratio(RuneWinWindow *window, float width, float height, RuneWinSizingAdjust adjust);
void rune_win_set_size_limits(RuneWinWindow *window, int32_t min_w, int32_t min_h, int32_t max_w, int32_t max_h);
typedef struct {
    int32_t x, y, content_x, content_y;
    uint32_t width, height;
    double scale;
    int32_t visible, maximized, minimized, fullscreen;
    int32_t has_restore, restore_x, restore_y;
    uint32_t restore_width, restore_height;
    uint64_t display;
    int32_t display_x, display_y;
    uint32_t display_width, display_height;
} RuneWinPlacement;
// Call on the owning window thread. All reported bounds are physical desktop pixels.
int rune_win_placement(RuneWinWindow *window, RuneWinPlacement *placement);
int rune_win_frame_geometry(RuneWinWindow *window, RuneWinPlacement *placement,
                            uint32_t *outer_width, uint32_t *outer_height);
int rune_win_click_through(RuneWinWindow *window, int on);
int rune_win_set_concealed(RuneWinWindow *window, int on);
int rune_win_raise_without_focus(RuneWinWindow *window);
int rune_win_is_concealed(RuneWinWindow *window);
void rune_win_set_surface_limit(RuneWinWindow *window, uint32_t limit);
void rune_win_set_menu_query(RuneWinWindow *window, RuneWinMenuQueryScope query);
int rune_win_pointer_position(RuneWinWindow *window, double x, double y);
int rune_win_pointer_grab(RuneWinWindow *window, int mode);
int rune_win_raw_motion(RuneWinWindow *window, int enabled);
int rune_win_window_opacity(RuneWinWindow *window, uint8_t alpha, int zero);
int rune_win_surface_transparent(RuneWinWindow *window, int transparent);
uint32_t rune_win_os_build(void);
void rune_win_composition_topmost(RuneWinWindow *window, int enabled);
// 0 unavailable, 1 waiting for GPU, 2 hardware visual opaque, 3 hardware visual premultiplied.
int32_t rune_win_backdrop_surface(RuneWinWindow *window);
int32_t rune_win_material_topmost(RuneWinWindow *window, int32_t topmost);
int32_t rune_win_material_available(RuneWinWindow *window);
int32_t rune_win_material_saver(RuneWinWindow *window);
int32_t rune_win_set_composition_attribute(void *hwnd, uint32_t which, int32_t value);
typedef enum {
    RUNE_CURSOR_ARROW, RUNE_CURSOR_HAND, RUNE_CURSOR_TEXT, RUNE_CURSOR_MOVE,
    RUNE_CURSOR_DENIED, RUNE_CURSOR_COLUMN, RUNE_CURSOR_ROW, RUNE_CURSOR_CROSS,
    RUNE_CURSOR_HIDDEN, RUNE_CURSOR_NWSE, RUNE_CURSOR_NESW,
    RUNE_CURSOR_PROGRESS, RUNE_CURSOR_WAIT, RUNE_CURSOR_HELP
} RuneWinCursor;
void rune_win_cursor(RuneWinWindow *window, RuneWinCursor kind);
int rune_win_cursor_image(RuneWinWindow *window, const uint8_t *rgba, int32_t width, int32_t height,
                          int32_t target_width, int32_t target_height, int32_t x_hot, int32_t y_hot, int32_t crisp);
int32_t rune_win_drag_resize(RuneWinWindow *window, int32_t hit);
void rune_win_titlebar(RuneWinWindow *window, int32_t double_click);
void rune_win_ime_state(RuneWinWindow *window, int32_t enabled, int32_t reset);
typedef struct { uint64_t hkl; int32_t ime, detached; } RuneWinImeLayout;
RuneWinImeLayout rune_win_ime_layout(RuneWinWindow *window);
int32_t rune_win_ime_sync(RuneWinWindow *window, RuneWinWindow *source, uint64_t owner, int32_t enabled,
                          int32_t associate, int32_t reset, const float *area, double scale);
int32_t rune_win_ime_target(RuneWinWindow *window, uint64_t owner, int32_t enabled, int32_t reset);
void rune_win_ime_area(RuneWinWindow *window, RuneWinWindow *source, const float *area, double scale);
void rune_win_ime_document(RuneWinWindow *window, const uint16_t *text, uint32_t length,
                           uint32_t feed, uint32_t word, uint32_t count);
typedef struct RuneWinDropTarget RuneWinDropTarget;
RuneWinDropTarget *rune_win_drop_attach(RuneWinWindow *window);
void rune_win_drop_detach(RuneWinDropTarget *target);
void rune_win_ime_caret(RuneWinWindow *window, int32_t x, int32_t y);

#ifdef __cplusplus
}
#endif

#endif

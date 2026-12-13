#ifndef RUNE_DESKTOP_SERVICES_H
#define RUNE_DESKTOP_SERVICES_H
#include <stddef.h>
#include <stdint.h>
#include "RuneDesktopHotkeys.h"
#include "RuneClipboardWatch.h"
#include "RuneSelection.h"
#include "RuneBitmap.h"
#include "RuneDesktopSpell.h"
#include "RuneNetwork.h"
#include "RuneClock.h"
#include "RuneLinuxTray.h"
#include "RuneLinuxTaskbar.h"
#include "RuneWaylandExport.h"
#include "RuneDesktopOpenUrlActivation.h"

#ifdef __cplusplus
extern "C" {
#endif

/* A list of clipboard representations. All input data is copied and all returned
   pointers are valid until the list is freed. A zero-length value is supported. */
typedef struct RuneMimeData RuneMimeData;
RuneMimeData *rune_mime_create(void);
void rune_mime_free(RuneMimeData *list);
int rune_mime_add(RuneMimeData *list, const char *type, const uint8_t *bytes, size_t length);
size_t rune_mime_count(const RuneMimeData *list);
const char *rune_mime_type(const RuneMimeData *list, size_t index);
const uint8_t *rune_mime_bytes(const RuneMimeData *list, size_t index, size_t *length);

/* Commit returns the clipboard revision this write owns, or -1 on failure.
   An expected revision of -1 clears unconditionally. */
int64_t rune_clipboard_write(const RuneMimeData *list, int concealed);
RuneMimeData *rune_clipboard_read(void);
int64_t rune_clipboard_revision(void);
int rune_clipboard_clear(int64_t expected);
int rune_desktop_open_url(const char *url);
#if defined(_WIN32)
int rune_windows_open_path(const uint16_t *wide, int reveal);
#elif defined(__linux__) && !defined(__ANDROID__)
int rune_linux_open_path(const char *path, const char *uri, const char *app_id, int reveal);
/* XDG Background, on a dedicated connection. Pass a NULL-terminated argv for
   custom arguments only. The result is 1 enabled, 0 disabled, -1 failed,
   -2 unsupported, -3 denied. Release any diagnostic with rune_login_item_free. */
int rune_linux_login_item(const char *app_id, int enabled, const char *const *argv, char **diagnostic);
void rune_login_item_free(char *diagnostic);

typedef struct {
    double width_mm, height_mm;
    double margin_top_mm, margin_bottom_mm, margin_left_mm, margin_right_mm;
} RunePortalPageSize;

/* Includes PreparePrint and Print. The caller retains the PDF descriptor.
   1 = response in status, 0 = portal unavailable, -1 = failure. */
int rune_linux_print_pdf(const char *app_id, int fd, const char *job, const char *paper,
    const char *orientation, uint32_t copies, RunePortalPageSize size,
    uint32_t *status, char **diagnostic);
void rune_print_free(char *diagnostic);
#endif
#if defined(__linux__) && !defined(__ANDROID__)
int rune_desktop_linux_call(void (*work)(void *), void *context);
#define RUNE_LINUX_CLIPBOARD_TIMEOUT_MS 2000
/* 1 completed, 0 no host, -1 cancelled before the UI thread claimed it. */
int rune_desktop_linux_call_bounded(void (*work)(void *), void *context, uint32_t timeout_ms);
void rune_desktop_linux_connect(uint32_t window_id);
/* Thread-safe. A live wl_data_device takes precedence over an idle XWayland connection. */
int rune_desktop_linux_window_device_ready(void);
/* A GTK layer surface uses a different Wayland connection from SDL. Bind
   once for the run and keep the source after the last surface is gone. */
void rune_desktop_linux_overlay_connect(void *display);
void rune_desktop_linux_overlay_scope(int delta);
int rune_desktop_linux_overlay_pump(void);
/* A layer-shell activation serial is scoped to its source surface and
   display. The seat, if returned, is borrowed for this event-loop turn. */
void rune_desktop_linux_overlay_activation_watch(void *display, void *surface, int enabled);
void *rune_desktop_linux_overlay_activation_input(void *display, void *surface, uint32_t *serial);
void rune_desktop_linux_overlay_end(void);
int rune_desktop_linux_unfocused_clipboard(void);
/* Only succeeds on the owning UI thread with a valid Wayland input serial. */
int rune_desktop_linux_focused_write(void);
int rune_desktop_linux_right_alt_is_altgr(uint32_t window_id);
/* Wayland logical positions. Returns 1 on success, -1 when unsupported,
   -2 for a position outside the surface, -3 without focus, or 0 on I/O failure. */
int rune_desktop_wayland_pointer_position(uint32_t window_id, double x, double y);
int rune_desktop_wayland_pointer_grab(uint32_t window_id, int mode);
typedef void (*RuneWaylandRelativeSink)(uint32_t window_id, uint32_t wake_type, double dx, double dy, int logical);
int rune_desktop_wayland_relative_motion(uint32_t window_id, uint32_t wake_type, RuneWaylandRelativeSink sink);
/* Register the host thread's SDL pump check before connecting its first window. */
void rune_desktop_linux_set_wheel_scope(int (*is_collecting)(void));
/* Native Wayland contacts use logical wl_surface coordinates and a seat-local finger ID.
   Phases are down (0), motion (1), up (2), and cancel (3). */
typedef void (*RuneWaylandTouchSink)(uint32_t window_id, uint32_t seat_id, int32_t finger_id,
                                    int32_t phase, double surface_x, double surface_y);
void rune_desktop_linux_set_touch_sink(RuneWaylandTouchSink sink);
int rune_desktop_linux_has_native_touch(uint32_t window_id);
void rune_desktop_linux_forget_touch_window(uint32_t window_id);
int rune_desktop_linux_drag_window(uint32_t window_id, int direction);
/* Window menu capability. 0 = unavailable, 1 = on press, 2 = on release.
   Pointer coordinates are in the same window units as SDL mouse events. */
int rune_desktop_linux_window_menu_trigger(uint32_t window_id);
int rune_desktop_linux_window_menu(uint32_t window_id, int keyboard, int x, int y);
/* A matched physical Wayland wheel-axis frame carries logical surface points.
   SDL lines are signed in Rune's directions. Other inputs keep SDL's units. */
int rune_desktop_linux_wheel_points(uint32_t window_id, float x, float y, float *px, float *py);
/* 0 = no matching frame, 1 = surface points, 2 = fractional line notches.
   phase is 0 for changed, 1 for began and 2 for ended. */
int rune_desktop_linux_wheel(uint32_t window_id, float x, float y, float *dx, float *dy, int *phase);
void rune_desktop_linux_pump(void);
void rune_desktop_linux_disconnect(void);
/* Host-thread operations on X11 PRIMARY or the Wayland seat's primary selection.
   A read replies exactly once, possibly on a worker. The bytes are borrowed
   during the callback only. Missing/empty selections supply NULL. */
typedef void (*RunePrimaryReply)(void *context, const uint8_t *bytes, size_t count);
void rune_linux_primary_write(const uint8_t *bytes, size_t count);
void rune_linux_primary_read(RunePrimaryReply reply, void *context);
/* Bytes of one MIME type on PRIMARY, replying exactly once as above (upstream c8d492dda). */
void rune_linux_primary_read_format(const char *mime, RunePrimaryReply reply, void *context);
/* Drag offers can defer generating files until a destination asks for data.
   Success transfers context ownership to the list. The callback can run once on
   a pipe writer, even after the drag ends. Its output is borrowed until return. */
typedef struct RuneMimeOutput RuneMimeOutput;
typedef void (*RuneMimeProvide)(void *context, RuneMimeOutput *output);
typedef void (*RuneMimeDispose)(void *context);
/* Defer building PRIMARY until a peer asks. A successful offer keeps
   context until cancellation. Both callbacks run on the host thread.
   Provide invokes reply synchronously and does not retain its output. */
typedef void (*RunePrimaryProvide)(void *context, RunePrimaryReply reply, void *output);
int rune_linux_primary_offer(void *context, RunePrimaryProvide provide, RuneMimeDispose cancelled);
typedef uint8_t (*RuneDirectSave)(void *context, const uint8_t *uri, size_t length);
int rune_mime_add_provider(RuneMimeData *list, const char *type, void *context,
                           RuneMimeProvide provide, RuneMimeDispose dispose);
int rune_mime_supply(RuneMimeOutput *output, const uint8_t *bytes, size_t length);
/* XDS v0. Callbacks return S (success), F (URI-list fallback) or E (error). */
int rune_mime_direct_save(RuneMimeData *list, const char *name, void *context,
                          RuneDirectSave save, RuneMimeDispose dispose);
typedef struct RuneLinuxDrag RuneLinuxDrag;
int rune_linux_drag_supports_direct_save(const RuneLinuxDrag *drag);
typedef struct {
    const uint8_t *rgba; /* Straight-alpha sRGB pixels, top row first. */
    size_t size;
    int32_t width, height;
    int32_t display_width, display_height, hotspot_x, hotspot_y; /* Logical points. */
} RuneLinuxDragPreview;
RuneLinuxDrag *rune_linux_drag_open(uint32_t window_id);
RuneLinuxDrag *rune_linux_overlay_drag_open(void *gtk_window);
typedef struct RuneOverlayDrop RuneOverlayDrop;
enum { RuneGtkDropEnter, RuneGtkDropMove, RuneGtkDropLeave, RuneGtkDropCommit, RuneGtkDropCancel };
typedef struct {
    int32_t phase, x, y, text;
    uint32_t allowed, selected;
    int32_t shift, control, alt, logo;
    const uint8_t *bytes; /* Borrowed MIME text or URI list during this callback. */
    size_t count;
    int32_t has_alternate_text; /* Availability only until a real drop. */
    const uint8_t *alternate_text;
    size_t alternate_count;
} RuneOverlayDropEvent;
typedef uint32_t (*RuneOverlayDropDispatch)(void *, const RuneOverlayDropEvent *);
RuneOverlayDrop *rune_linux_overlay_drop_open(void *gtk_window, void *owner, RuneOverlayDropDispatch dispatch);
/* Resolve the single Ask offer retained by this destination. 0 rejects it. */
void rune_linux_overlay_drop_finish(RuneOverlayDrop *drop, uint32_t operation);
void rune_linux_overlay_drop_close(RuneOverlayDrop *drop);
/* begin takes ownership of the MIME list, including on failure. */
int rune_linux_drag_begin(RuneLinuxDrag *drag, RuneMimeData *payload, unsigned operations, int within_app);
/* The optional preview is borrowed for the duration of this call only. */
int rune_linux_drag_begin_with_preview(RuneLinuxDrag *drag, RuneMimeData *payload, unsigned operations,
                                       int within_app, const RuneLinuxDragPreview *preview);
enum { RUNE_DRAG_NOT_ACCEPTED = 0x100, RUNE_DRAG_ESCAPED = 0x200 };
/* Returns -1 while waiting, 0 on an unspecified abort, a RUNE_DRAG_* reason,
   or the negotiated copy (1), move (2), or link (4). */
int rune_linux_drag_poll(RuneLinuxDrag *drag);
void rune_linux_drag_close(RuneLinuxDrag *drag);
/* Wayland's private data-device queue is owned by the SDL host. The Swift
   session negotiates each offer and sends effects back on the same thread.
   The caller owns payload, which carries offered MIME names or one read. */
typedef enum {
    RuneDropEnter, RuneDropMotion, RuneDropLeave, RuneDropRelease, RuneDropSelected,
    RuneDropAllowed, RuneDropReadBytes, RuneDropReadTimeout, RuneDropReadError,
    RuneDropReadTooLarge, RuneDropDisconnected, RuneDropReset
} RuneWaylandDropKind;
typedef struct {
    RuneWaylandDropKind kind;
    uint32_t offer, serial, version, allowed, selected;
    uint64_t token, attempt;
    float x, y;
    int muted, has_allowed;
    RuneMimeData *payload;
} RuneWaylandDropEvent;
// The mapping from surfaces to SDL IDs also routes wheel input. Bind
// external file offers independently of that window lifetime.
int rune_wayland_drop_bind(uint32_t window, int enabled);
int rune_wayland_drop_poll(uint32_t window, RuneWaylandDropEvent *out);
void rune_wayland_drop_accept(uint32_t window, uint32_t offer, uint32_t serial, const char *mime);
void rune_wayland_drop_actions(uint32_t window, uint32_t offer, uint32_t mask, uint32_t preferred);
void rune_wayland_drop_read(uint32_t window, uint32_t offer, uint64_t attempt,
                            const char *mime, size_t max_bytes, uint32_t timeout_ms);
void rune_wayland_drop_cancel_read(uint32_t window, uint64_t attempt);
void rune_wayland_drop_finish(uint32_t window, uint32_t offer);
void rune_wayland_drop_destroy(uint32_t window, uint32_t offer);
void rune_wayland_drop_flush(uint32_t window);
int rune_wayland_drop_pending(uint32_t window);
int rune_wayland_owns_drop(uint32_t window_id);

/* The private Wayland drag source advertises only a one-time identifier.
   Swift retains the typed payload and drives the protocol from these events.
   Channel callbacks run synchronously on the SDL data-device dispatch thread. */
typedef struct RuneWaylandPayloadChannel RuneWaylandPayloadChannel;
typedef enum {
    RunePayloadEnter, RunePayloadMotion, RunePayloadLeave, RunePayloadDrop, RunePayloadAction,
    RunePayloadCancelled, RunePayloadFinished, RunePayloadCancelLocal,
    RunePayloadSeatRemoved, RunePayloadDisplayLost, RunePayloadShutdown
} RuneWaylandPayloadKind;
typedef struct {
    RuneWaylandPayloadKind kind;
    uint32_t seat, window, offer, serial, version, selected;
    uint64_t token, drag;
    float x, y;
} RuneWaylandPayloadEvent;
typedef void (*RuneWaylandPayloadDispatch)(void *owner, RuneWaylandPayloadChannel *channel,
                                            const RuneWaylandPayloadEvent *event);
typedef struct {
    RuneWaylandPayloadChannel *channel;
    void *owner;
    uint64_t token;
    uint32_t serial, seat, version;
    int can_start;
} RuneWaylandPayloadWindow;
int rune_wayland_payload_window(uint32_t window, RuneWaylandPayloadWindow *out);
void rune_wayland_payload_bind(RuneWaylandPayloadChannel *, void *owner, RuneWaylandPayloadDispatch);
void rune_wayland_payload_unregister(RuneWaylandPayloadChannel *, uint32_t window, uint64_t token);
int rune_wayland_payload_start(RuneWaylandPayloadChannel *, uint32_t window, uint32_t serial,
                                uint64_t drag, const char *mime, uint32_t actions);
void rune_wayland_payload_accept(RuneWaylandPayloadChannel *, uint32_t offer, uint32_t serial, const char *mime);
void rune_wayland_payload_actions(RuneWaylandPayloadChannel *, uint32_t offer, uint32_t allowed, uint32_t preferred);
void rune_wayland_payload_finish(RuneWaylandPayloadChannel *, uint32_t offer);
void rune_wayland_payload_destroy_offer(RuneWaylandPayloadChannel *, uint32_t offer);
void rune_wayland_payload_destroy_source(RuneWaylandPayloadChannel *, uint64_t drag);
void rune_wayland_payload_flush(RuneWaylandPayloadChannel *);

#endif

/* A picker is configured and used synchronously. Results are native absolute
   paths encoded in UTF-8. show returns 1 on selection, 0 on cancel, -1 on error. */
typedef struct RuneDesktopPicker RuneDesktopPicker;
RuneDesktopPicker *rune_picker_create(void);
void rune_picker_free(RuneDesktopPicker *picker);
int rune_picker_filter(RuneDesktopPicker *picker, const char *name, const char *patterns);
/* add == 0 asks the OS not to record the choice in Recent files / Quick Access
   (FOS_DONTADDTORECENT on Windows; the XDG portal has no per-dialog opt-out). Default 1. */
void rune_picker_add_to_recent(RuneDesktopPicker *picker, int add);
/* Copies UTF-8 picker labels. NULL or empty keeps the system's localized
   text. Returns 0 on allocation failure. */
int rune_picker_labels(RuneDesktopPicker *picker, const char *confirm, const char *name_field);
/* Extension (no dot) a Save dialog appends when the user types none; NULL or "" clears it.
   Used by the Windows IFileDialog backend. Returns 0 on allocation failure. */
int rune_picker_default_extension(RuneDesktopPicker *picker, const char *extension);
int rune_picker_show(RuneDesktopPicker *picker, int save, int folders, int multiple,
                     const char *title, const char *directory, const char *filename);
// Positive one-based native choice, zero if unavailable or cancelled.
size_t rune_picker_selected_filter(const RuneDesktopPicker *picker);
#ifdef _WIN32
void rune_picker_parent(RuneDesktopPicker *picker, uintptr_t hwnd);
void rune_picker_standalone(RuneDesktopPicker *picker);
uint32_t rune_picker_thread_id(void);
int rune_picker_close_dialogs(uint32_t thread_id);
#endif
#ifdef __linux__
typedef struct RunePortalPicker RunePortalPicker;
RunePortalPicker *rune_portal_picker_create(const char *parent, const char *app_id);
int rune_picker_show_fallback(RunePortalPicker *, RuneDesktopPicker *, int save, int folders, int multiple,
                              const char *title, const char *directory, const char *filename);
/* Cancellation is thread safe. Free only after the worker has returned. */
void rune_portal_picker_cancel(RunePortalPicker *);
void rune_portal_picker_free(RunePortalPicker *);
const char *rune_portal_picker_error(const RunePortalPicker *);
/* 1 = answer, 0 = cancelled, -1 = failure, -2 = portal unavailable (allow GTK fallback). */
int rune_portal_picker_show(RunePortalPicker *, RuneDesktopPicker *, int save, int folders, int multiple,
                            const char *title, const char *directory, const char *filename);
// Sequence of kind byte (1 glob, 2 MIME) followed by a NUL-terminated UTF-8 value.
int rune_picker_filter_items(RuneDesktopPicker *picker, const char *name, const uint8_t *items, size_t length);
#endif
size_t rune_picker_count(const RuneDesktopPicker *picker);
const char *rune_picker_path(const RuneDesktopPicker *picker, size_t index);

#ifdef __cplusplus
}
#endif
#endif

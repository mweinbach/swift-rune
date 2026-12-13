#pragma once
#include "CRuneLinux.h"

/* One SDL parent, one native connection/queue and its ordered popup tree.
 * Neither a popup nor a group takes ownership of the SDL window. */
typedef struct RuneLinuxPopupGroup RuneLinuxPopupGroup;
typedef struct RuneLinuxPopup RuneLinuxPopup;

typedef enum {
    RunePopupOK, RunePopupNoBackend, RunePopupNoParent, RunePopupNoProtocol, RunePopupNoRenderer,
    RunePopupBadSerial, RunePopupNotTopmost, RunePopupNoReposition, RunePopupNoScale,
    RunePopupBadGeometry, RunePopupSurfaceFailed, RunePopupBackendFailed
} RuneLinuxPopupResult;

typedef enum { RunePopupPointer, RunePopupTouch, RunePopupKeyboard } RuneLinuxPopupInputKind;
typedef struct {
    uint32_t seat, serial;
    uint64_t generation;
    RuneLinuxPopupInputKind kind;
} RuneLinuxPopupInput;

// Feed the Wayland seat listener into Rune's serial state machine. Events
// carry protocol IDs only. The callback runs synchronously on the SDL thread
// and the context is borrowed until the group disconnects.
typedef enum {
    RuneSerialSeatAdded, RuneSerialSeatRemoved, RuneSerialCapabilities,
    RuneSerialPointerEnter, RuneSerialPointerLeave, RuneSerialButton,
    RuneSerialTouchDown, RuneSerialKeyboardEnter, RuneSerialKeyboardLeave, RuneSerialKey,
    RuneSerialFocusLost, RuneSerialSurfaceDestroyed, RuneSerialActivation, RuneSerialGrab
} RuneLinuxSerialEvent;
typedef struct {
    uint32_t seat, serial, surface;
    RuneLinuxPopupInputKind kind;
} RuneLinuxSerialValue;
typedef bool (*RuneLinuxSerialObserver)(void *context, RuneLinuxSerialEvent event, uint32_t seat,
                                        uint32_t surface, uint32_t value, bool down, RuneLinuxSerialValue *out);
void rune_linux_popups_serial_observer(RuneLinuxPopupGroup *group, void *context, RuneLinuxSerialObserver observer);
void rune_linux_popups_focus(RuneLinuxPopupGroup *group, bool focused);

typedef struct {
    // Wayland: xdg_positioner in parent-local logical coordinates.
    int32_t width, height, anchorX, anchorY, anchorWidth, anchorHeight;
    int32_t offsetX, offsetY, parentWidth, parentHeight;
    uint32_t anchor, gravity, constraints, parentSerial;
    bool reactive, hasParentSerial;
    // X11: resolved physical coordinates in the root window.
    int32_t x, y;
    uint32_t pixelWidth, pixelHeight;
    float scale;
} RuneLinuxPopupPlacement;

typedef struct {
    // Wayland: parent-local logical popup geometry. X11 uses the placement directly.
    int32_t x, y, width, height;
    float scale;
    uint32_t serial, token;
} RuneLinuxPopupConfiguration;

typedef struct { int32_t left, top, right, bottom; } RuneLinuxPopupWorkArea;
typedef struct {
    void *sdlWindow, *sdlContext;
    void *display, *context, *draw, *read;
    uint32_t api;
} RuneLinuxPopupBinding;

RuneLinuxPopupGroup *rune_linux_popups_connect(RuneLinuxWindow *host);
void rune_linux_popups_disconnect(RuneLinuxPopupGroup *group);
bool rune_linux_popups_wayland(const RuneLinuxPopupGroup *group);
void rune_linux_popups_pump(RuneLinuxPopupGroup *group);
bool rune_linux_popups_latest(RuneLinuxPopupGroup *group, RuneLinuxPopupInput *out);
bool rune_linux_popups_keyboard(const RuneLinuxPopupGroup *group);
int32_t rune_linux_popups_repeat_wait(const RuneLinuxPopupGroup *group);
bool rune_linux_popup_origin(RuneLinuxPopupGroup *group, RuneLinuxPopup *parent,
                             int32_t *x, int32_t *y, float *scale);
bool rune_linux_popup_work_area(int32_t x, int32_t y, RuneLinuxPopupWorkArea *out);

RuneLinuxPopup *rune_linux_popup_create(RuneLinuxPopupGroup *group, RuneLinuxPopup *parent,
                                         const RuneLinuxPopupPlacement *placement, bool passive,
                                         const RuneLinuxPopupInput *grab, RuneLinuxPopupResult *result);
RuneLinuxPopupResult rune_linux_popup_reposition(RuneLinuxPopup *popup,
                                                  const RuneLinuxPopupPlacement *placement, uint32_t token);
bool rune_linux_popup_configuration(RuneLinuxPopup *popup, RuneLinuxPopupConfiguration *out);
bool rune_linux_popup_bound(RuneLinuxPopup *popup, RuneLinuxPopupBinding *previous);
void rune_linux_popup_restore(RuneLinuxPopupBinding previous);
void *rune_linux_popup_gl_proc(const char *name);
bool rune_linux_popup_present(RuneLinuxPopup *popup);
bool rune_linux_popup_waiting(const RuneLinuxPopup *popup);
// Each event's text is owned by the caller; release it with rune_linux_free.
bool rune_linux_popup_next(RuneLinuxPopup *popup, RuneLinuxEvent *event);
bool rune_linux_popup_dismissed(const RuneLinuxPopup *popup);
bool rune_linux_popup_failed(const RuneLinuxPopup *popup);
bool rune_linux_popup_grabbed(const RuneLinuxPopup *popup);
void rune_linux_popup_close(RuneLinuxPopup *popup);

#if defined(__linux__) && !defined(__ANDROID__)
#include "LinuxPopupWaylandInternal.h"
#include <xkbcommon/xkbcommon.h>
#include <xkbcommon/xkbcommon-compose.h>
#include "LinuxXkbText.h"
#include "LinuxXkbModifiers.h"
#include <sys/stat.h>
#include <sys/mman.h>
#include <unistd.h>
#include <locale.h>
#include <time.h>
#include <math.h>

struct PopupAxis {
    float raw, discrete, ticks;
    bool stop;
};

struct PopupTouch {
    RuneLinuxPopup *target;
    int32_t id;
    float x, y;
};

struct PopupWaylandSeat {
    RuneLinuxPopupGroup *group;
    struct PopupWaylandSeat *next;
    uint32_t name;
    struct wl_seat *seat;
    struct wl_pointer *pointer;
    struct wl_touch *touch;
    struct wl_keyboard *keyboard;
    struct wl_surface *pointerSurface, *keyboardSurface;
    uint32_t pointerID, keyboardID;
    struct {
        RuneLinuxPopup *target;
        float x, y;
    } capture[6]; // SDL buttons 1...5 retain independent press owners.
    uint32_t capabilities;
    float x, y;
    struct PopupAxis axis[2];
    uint32_t axisSource;
    bool hasAxisSource, axisActive;
    struct PopupTouch contact[16];
    struct xkb_state *keys;
    RuneXkbMasks masks;
    struct xkb_compose_state *compose;
    bool swallowingEscape;
    int keymapFd;
    size_t keymapSize;
    unsigned modifiers;
    uint32_t repeatKey;
    int32_t rate, delay;
    double repeatDue;
};

typedef struct PopupWaylandSeat Seat;

static void reset_compose(Seat *seat) {
    if (seat->compose) xkb_compose_state_reset(seat->compose);
    seat->swallowingEscape = false;
}

static double now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

static RuneLinuxPopup *find(Seat *seat, struct wl_surface *surface) {
    if (!surface) return NULL;
    for (RuneLinuxPopup *p = seat->group->first; p; p = p->next)
        if (p->wl && p->wl->surface == surface) return p;
    return NULL;
}

static void pressed(Seat *seat, struct wl_surface *surface, uint32_t serial, RuneLinuxPopupInputKind kind) {
    RuneLinuxPopupGroup *group = seat->group;
    if (!surface || (surface != group->wl->owner && !find(seat, surface))) return;
    struct PopupWaylandGroup *wl = group->wl;
    wl->grab_surface = popup_wl_id(surface);
    if (!++wl->input_generation) ++wl->input_generation;
    group->latest = (RuneLinuxPopupInput){
        .serial = serial, .seat = seat->name, .kind = kind, .generation = wl->input_generation
    };
}

struct wl_seat *popup_wl_live_seat(RuneLinuxPopupGroup *group, uint32_t name) {
    for (Seat *s = group->wl->seats; s; s = s->next) if (s->name == name) return s->seat;
    return NULL;
}

struct wl_seat *popup_wl_seat_for_grab(RuneLinuxPopupGroup *group, const RuneLinuxPopupInput *serial) {
    RuneLinuxPopupInput latest;
    if (!popup_wl_latest(group, &latest) || latest.serial != serial->serial ||
        latest.seat != serial->seat || latest.kind != serial->kind) return NULL;
    return popup_wl_live_seat(group, serial->seat);
}

static RuneLinuxPopup *pointed(Seat *seat) {
    return find(seat, seat->pointerSurface);
}

static void pointer_position(Seat *seat, wl_fixed_t x, wl_fixed_t y, RuneLinuxEventKind kind) {
    seat->x = (float)wl_fixed_to_double(x);
    seat->y = (float)wl_fixed_to_double(y);
    RuneLinuxPopup *popup = pointed(seat);
    if (!popup) return;
    for (size_t i = 1; i < SDL_arraysize(seat->capture); ++i) {
        if (seat->capture[i].target == popup) {
            seat->capture[i].x = seat->x;
            seat->capture[i].y = seat->y;
        }
    }
    popup_enqueue(popup, (RuneLinuxEvent){
        .kind = kind, .x = seat->x, .y = seat->y, .modifiers = seat->modifiers
    });
}

static void pointer_leave(void *data, struct wl_pointer *pointer, uint32_t serial, struct wl_surface *surface);

static void pointer_enter(void *data, struct wl_pointer *pointer, uint32_t serial,
                          struct wl_surface *surface, wl_fixed_t x, wl_fixed_t y) {
    Seat *seat = data;
    if (seat->pointerSurface && seat->pointerSurface != surface)
        pointer_leave(data, pointer, serial, seat->pointerSurface);
    seat->pointerSurface = surface;
    seat->pointerID = popup_wl_id(surface);
    if (surface) popup_wl_observe(seat->group, RuneSerialPointerEnter, seat->name, seat->pointerID, 0, false);
    pointer_position(seat, x, y, RuneLinuxEnter);
}

static void pointer_leave(void *data, struct wl_pointer *pointer, uint32_t serial, struct wl_surface *surface) {
    Seat *seat = data;
    if (seat->pointerSurface != surface) return;
    popup_enqueue(find(seat, surface), (RuneLinuxEvent){ .kind = RuneLinuxLeave });
    if (seat->pointerID) popup_wl_observe(seat->group, RuneSerialPointerLeave, seat->name, seat->pointerID, 0, false);
    seat->pointerID = 0;
    seat->pointerSurface = NULL;
    seat->hasAxisSource = seat->axisActive = false;
    memset(seat->axis, 0, sizeof seat->axis);
}

static void pointer_motion(void *data, struct wl_pointer *pointer, uint32_t time, wl_fixed_t x, wl_fixed_t y) {
    pointer_position(data, x, y, RuneLinuxMotion);
}

static void pointer_button(void *data, struct wl_pointer *pointer, uint32_t serial,
                           uint32_t time, uint32_t button, uint32_t state) {
    Seat *seat = data;
    bool down = state == WL_POINTER_BUTTON_STATE_PRESSED;
    popup_wl_observe(seat->group, RuneSerialButton, seat->name, 0, serial, down);
    if (down) {
        reset_compose(seat);
        pressed(seat, seat->pointerSurface, serial, RunePopupPointer);
    }
    RuneLinuxPopup *popup = pointed(seat);
    if (down && !popup) {
        // SDL already handles presses in the parent. Other surfaces on the
        // shared connection also dismiss an ungrabbed popup.
        if (seat->pointerSurface && (seat->pointerSurface != seat->group->wl->owner ||
                                     !seat->group->wl->serial_observer)) {
            for (RuneLinuxPopup *item = seat->group->first; item; item = item->next) {
                if (item->passive || item->done || item->failed) continue;
                popup_enqueue(item, (RuneLinuxEvent){ .kind = RuneLinuxButton, .code = 0, .active = true });
                break;
            }
        }
        return;
    }
    int code;
    switch (button) {
    case 0x110: code = 1; break; // BTN_LEFT
    case 0x111: code = 3; break;
    case 0x112: code = 2; break;
    case 0x113: case 0x116: code = 4; break;
    case 0x114: case 0x115: code = 5; break;
    default: return;
    }
    float x = seat->x, y = seat->y;
    if (down) {
        seat->capture[code].target = popup;
        seat->capture[code].x = x;
        seat->capture[code].y = y;
    } else if (seat->capture[code].target) {
        popup = seat->capture[code].target;
        x = seat->capture[code].x;
        y = seat->capture[code].y;
        seat->capture[code].target = NULL;
    }
    popup_enqueue(popup, (RuneLinuxEvent){ .kind = RuneLinuxButton, .x = x, .y = y,
                                           .code = code, .modifiers = seat->modifiers, .active = down });
}

static bool axis_moves(struct PopupAxis axis) {
    return axis.raw || axis.discrete || axis.ticks;
}

static void pointer_frame(void *data, struct wl_pointer *pointer) {
    Seat *seat = data;
    struct PopupAxis v = seat->axis[0], h = seat->axis[1];
    bool ticks = h.ticks || v.ticks;
    bool precise = !ticks && !h.discrete && !v.discrete;
    bool continuous = seat->hasAxisSource && (seat->axisSource == WL_POINTER_AXIS_SOURCE_FINGER ||
                                              seat->axisSource == WL_POINTER_AXIS_SOURCE_CONTINUOUS);
    bool phased = wl_pointer_get_version(pointer) >= 5 && precise && (!seat->hasAxisSource || continuous);
    float gain = continuous ? 12.f : 1.f;
    float x = ticks ? -h.ticks / 120.f : precise ? -h.raw * gain : -h.discrete;
    float y = ticks ? -v.ticks / 120.f : precise ? -v.raw * gain : -v.discrete;
    bool stop = (v.stop || h.stop) && (!axis_moves(h) || h.stop) && (!axis_moves(v) || v.stop);
    if (x || y || (stop && seat->axisActive)) {
        // Match the desktop wheel bridge: 1 began, 0 moved, 2 ended.
        int phase = stop ? 2 : phased && !seat->axisActive ? 1 : 0;
        seat->axisActive = phased && !stop;
        popup_enqueue(pointed(seat), (RuneLinuxEvent){
            .kind = RuneLinuxWheel, .x = seat->x, .y = seat->y, .dx = x, .dy = y,
            .code = phase, .modifiers = seat->modifiers, .active = precise
        });
    }
    memset(seat->axis, 0, sizeof seat->axis);
    seat->hasAxisSource = false;
}

static void pointer_axis(void *data, struct wl_pointer *pointer, uint32_t time, uint32_t axis,
                         wl_fixed_t value) {
    Seat *seat = data;
    if (axis <= 1) seat->axis[axis].raw += (float)wl_fixed_to_double(value);
    if (wl_pointer_get_version(pointer) < 5) pointer_frame(data, pointer);
}

static void pointer_source(void *data, struct wl_pointer *pointer, uint32_t source) {
    Seat *seat = data;
    seat->axisSource = source;
    seat->hasAxisSource = true;
}

static void pointer_stop(void *data, struct wl_pointer *pointer, uint32_t time, uint32_t axis) {
    if (axis <= 1) ((Seat *)data)->axis[axis].stop = true;
}

static void pointer_discrete(void *data, struct wl_pointer *pointer, uint32_t axis, int32_t discrete) {
    if (axis > 1) return;
    Seat *seat = data;
    seat->axis[axis].discrete += discrete;
}

#ifdef WL_POINTER_AXIS_VALUE120_SINCE_VERSION
static void pointer_ticks(void *data, struct wl_pointer *pointer, uint32_t axis, int32_t ticks) {
    if (axis > 1) return;
    Seat *seat = data;
    seat->axis[axis].ticks += ticks;
}
#endif

static const struct wl_pointer_listener pointer_listener = {
    .enter = pointer_enter, .leave = pointer_leave, .motion = pointer_motion, .button = pointer_button,
    .axis = pointer_axis, .frame = pointer_frame, .axis_source = pointer_source,
    .axis_stop = pointer_stop, .axis_discrete = pointer_discrete,
#ifdef WL_POINTER_AXIS_VALUE120_SINCE_VERSION
    .axis_value120 = pointer_ticks,
#endif
};

static void touch_event(Seat *seat, struct PopupTouch *touch, RuneLinuxEventKind kind) {
    popup_enqueue(touch->target, (RuneLinuxEvent){
        .kind = kind, .x = touch->x, .y = touch->y, .touchDevice = seat->name,
        .fingerID = touch->id, .nativeTouch = true
    });
    if (kind == RuneLinuxTouchUp || kind == RuneLinuxTouchCancel) touch->target = NULL;
}

static void touch_down(void *data, struct wl_touch *device, uint32_t serial, uint32_t time,
                       struct wl_surface *surface, int32_t id, wl_fixed_t x, wl_fixed_t y) {
    Seat *seat = data;
    if (!surface) return;
    popup_wl_observe(seat->group, RuneSerialTouchDown, seat->name, popup_wl_id(surface), serial, true);
    reset_compose(seat);
    pressed(seat, surface, serial, RunePopupTouch);
    RuneLinuxPopup *target = find(seat, surface);
    if (!target) return;
    for (unsigned i = 0; i < SDL_arraysize(seat->contact); ++i) {
        struct PopupTouch *touch = &seat->contact[i];
        if (touch->target) continue;
        *touch = (struct PopupTouch){ target, id, (float)wl_fixed_to_double(x), (float)wl_fixed_to_double(y) };
        touch_event(seat, touch, RuneLinuxTouchDown);
        break;
    }
}

static void touch_up(void *data, struct wl_touch *device, uint32_t serial, uint32_t time, int32_t id) {
    Seat *seat = data;
    for (unsigned i = 0; i < SDL_arraysize(seat->contact); ++i) {
        struct PopupTouch *touch = &seat->contact[i];
        if (touch->target && touch->id == id) touch_event(seat, touch, RuneLinuxTouchUp);
    }
}

static void touch_motion(void *data, struct wl_touch *device, uint32_t time, int32_t id,
                         wl_fixed_t x, wl_fixed_t y) {
    Seat *seat = data;
    for (unsigned i = 0; i < SDL_arraysize(seat->contact); ++i) {
        struct PopupTouch *touch = &seat->contact[i];
        if (!touch->target || touch->id != id) continue;
        touch->x = (float)wl_fixed_to_double(x);
        touch->y = (float)wl_fixed_to_double(y);
        touch_event(seat, touch, RuneLinuxTouchMove);
    }
}

static void touch_cancel(void *data, struct wl_touch *device) {
    Seat *seat = data;
    for (unsigned i = 0; i < SDL_arraysize(seat->contact); ++i)
        if (seat->contact[i].target) touch_event(seat, &seat->contact[i], RuneLinuxTouchCancel);
}

static void touch_frame(void *data, struct wl_touch *device) {}
static void touch_shape(void *data, struct wl_touch *device, int32_t id, wl_fixed_t major, wl_fixed_t minor) {}
static void touch_orientation(void *data, struct wl_touch *device, int32_t id, wl_fixed_t angle) {}

static const struct wl_touch_listener touch_listener = {
    .down = touch_down, .up = touch_up, .motion = touch_motion, .frame = touch_frame, .cancel = touch_cancel,
    .shape = touch_shape, .orientation = touch_orientation
};

static void free_keys(Seat *seat) {
    if (seat->keymapFd >= 0) close(seat->keymapFd);
    seat->keymapFd = -1;
    xkb_state_unref(seat->keys);
    xkb_compose_state_unref(seat->compose);
    seat->keys = NULL;
    seat->compose = NULL;
    seat->swallowingEscape = false;
    seat->repeatDue = 0;
    seat->modifiers = 0;
}

static void keymap(void *data, struct wl_keyboard *keyboard, uint32_t format, int fd, uint32_t size) {
    Seat *seat = data;
    free_keys(seat);
    if (format != WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1 || size < 2 || size > 16 * 1024 * 1024) {
        close(fd);
        return;
    }
    // Compile the keyboard layout only when a popup receives keyboard focus.
    seat->keymapFd = fd;
    seat->keymapSize = size;
}

static void load_keys(Seat *seat) {
    if (seat->keymapFd < 0) return;
    struct stat info;
    if (fstat(seat->keymapFd, &info) != 0 || info.st_size < (off_t)seat->keymapSize) {
        free_keys(seat);
        return;
    }
    char *bytes = mmap(NULL, seat->keymapSize, PROT_READ, MAP_PRIVATE, seat->keymapFd, 0);
    close(seat->keymapFd);
    seat->keymapFd = -1;
    if (bytes == MAP_FAILED) return;
    struct xkb_context *ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    if (ctx) {
        struct xkb_keymap *map = xkb_keymap_new_from_buffer(ctx, bytes, seat->keymapSize - 1,
            XKB_KEYMAP_FORMAT_TEXT_V1, XKB_KEYMAP_COMPILE_NO_FLAGS);
        if (map) {
            seat->masks = rune_xkb_keymap_masks(map);
            seat->keys = xkb_state_new(map);
        }
        xkb_keymap_unref(map);
        const char *locale = setlocale(LC_CTYPE, NULL);
        struct xkb_compose_table *table = xkb_compose_table_new_from_locale(ctx, locale ? locale : "C",
            XKB_COMPOSE_COMPILE_NO_FLAGS);
        if (table) seat->compose = xkb_compose_state_new(table, XKB_COMPOSE_STATE_NO_FLAGS);
        xkb_compose_table_unref(table);
        xkb_context_unref(ctx);
    }
    munmap(bytes, seat->keymapSize);
}

static void keyboard_leave(void *data, struct wl_keyboard *keyboard, uint32_t serial, struct wl_surface *surface) {
    Seat *seat = data;
    if (seat->keyboardSurface != surface) return;
    popup_enqueue(find(seat, surface), (RuneLinuxEvent){ .kind = RuneLinuxFocus, .active = false });
    if (seat->keyboardID) popup_wl_observe(seat->group, RuneSerialKeyboardLeave, seat->name, seat->keyboardID, 0, false);
    seat->keyboardID = 0;
    seat->keyboardSurface = NULL;
    seat->repeatDue = 0;
    reset_compose(seat);
}

static void keyboard_enter(void *data, struct wl_keyboard *keyboard, uint32_t serial,
                           struct wl_surface *surface, struct wl_array *keys) {
    Seat *seat = data;
    if (seat->keyboardSurface && seat->keyboardSurface != surface)
        keyboard_leave(data, keyboard, serial, seat->keyboardSurface);
    seat->keyboardSurface = surface;
    seat->keyboardID = popup_wl_id(surface);
    if (surface) popup_wl_observe(seat->group, RuneSerialKeyboardEnter, seat->name, seat->keyboardID, 0, false);
    RuneLinuxPopup *popup = find(seat, surface);
    if (!popup) return;
    load_keys(seat);
    popup_enqueue(popup, (RuneLinuxEvent){ .kind = RuneLinuxFocus, .active = true });
}

static void deliver_key(Seat *seat, RuneLinuxPopup *popup, uint32_t key, bool down, bool repeat) {
    xkb_keysym_t symbol = seat->keys ? xkb_state_key_get_one_sym(seat->keys, key + 8) : XKB_KEY_NoSymbol;
    enum xkb_compose_status status = XKB_COMPOSE_NOTHING;
    if (seat->compose && down && !repeat) {
        if (seat->modifiers & (RuneLinuxControl | RuneLinuxSuper))
            xkb_compose_state_reset(seat->compose);
        else if (xkb_compose_state_feed(seat->compose, symbol) == XKB_COMPOSE_FEED_ACCEPTED)
            status = xkb_compose_state_get_status(seat->compose);
    }
    if (status == XKB_COMPOSE_CANCELLED) xkb_compose_state_reset(seat->compose);
    if (symbol == XKB_KEY_Escape) {
        // Let Escape cancel a pending dead key before the popup can dismiss.
        // A fresh press recovers if the prior release was lost.
        if (status == XKB_COMPOSE_CANCELLED) {
            seat->swallowingEscape = true;
            return;
        }
        if (seat->swallowingEscape) {
            if (!repeat) seat->swallowingEscape = false;
            if (!down || repeat) return;
        }
    }
    popup_key(popup, symbol, key, seat->modifiers, down, repeat);
    if (!down || !seat->keys || status == XKB_COMPOSE_COMPOSING || status == XKB_COMPOSE_CANCELLED) return;
    RuneXkbText text;
    const char *utf8;
    if (status == XKB_COMPOSE_COMPOSED) {
        utf8 = rune_xkb_read_utf8(&text, rune_xkb_compose_fill, seat->compose, 0);
        xkb_compose_state_reset(seat->compose);
    } else {
        utf8 = rune_xkb_read_utf8(&text, rune_xkb_key_fill, seat->keys, key + 8);
    }
    popup_text(popup, utf8, seat->modifiers, repeat);
    g_free(text.heap);
}

static void keyboard_key(void *data, struct wl_keyboard *keyboard, uint32_t serial, uint32_t time,
                         uint32_t key, uint32_t state) {
    Seat *seat = data;
    bool down = state == WL_KEYBOARD_KEY_STATE_PRESSED;
    popup_wl_observe(seat->group, RuneSerialKey, seat->name, 0, serial, down);
    if (key > UINT32_MAX - 8) return;
    if (down) pressed(seat, seat->keyboardSurface, serial, RunePopupKeyboard);
    RuneLinuxPopup *popup = find(seat, seat->keyboardSurface);
    if (!popup) return;
    load_keys(seat);
    deliver_key(seat, popup, key, down, false);
    if (down && seat->keys && seat->rate &&
        xkb_keymap_key_repeats(xkb_state_get_keymap(seat->keys), key + 8)) {
        seat->repeatDue = now() + seat->delay;
        seat->repeatKey = key;
    } else if (key == seat->repeatKey) seat->repeatDue = 0;
}

static void keyboard_mods(void *data, struct wl_keyboard *keyboard, uint32_t serial,
                          uint32_t depressed, uint32_t latched, uint32_t locked, uint32_t group) {
    Seat *seat = data;
    if (!seat->keys && find(seat, seat->keyboardSurface)) load_keys(seat);
    if (!seat->keys) return;
    xkb_state_update_mask(seat->keys, depressed, latched, locked, 0, 0, group);
#define MOD(name) (xkb_state_mod_name_is_active(seat->keys, name, XKB_STATE_MODS_EFFECTIVE) > 0)
#define LED(name) (xkb_state_led_name_is_active(seat->keys, name) > 0)
    seat->modifiers = (MOD(XKB_MOD_NAME_SHIFT) ? RuneLinuxShift : 0) |
                      (MOD(XKB_MOD_NAME_CTRL) ? RuneLinuxControl : 0) |
                      rune_xkb_virtual_bits(seat->masks, xkb_state_serialize_mods(seat->keys, XKB_STATE_MODS_EFFECTIVE)) |
                      (MOD(XKB_MOD_NAME_CAPS) ? RuneLinuxCapsLock : 0) |
                      (MOD(XKB_MOD_NAME_NUM) ? RuneLinuxNumLock : 0) |
                      (LED(XKB_LED_NAME_SCROLL) ? RuneLinuxScrollLock : 0);
#undef MOD
#undef LED
}

static void keyboard_repeat(void *data, struct wl_keyboard *keyboard, int32_t rate, int32_t delay) {
    Seat *seat = data;
    seat->rate = SDL_clamp(rate, 0, 1000);
    seat->delay = SDL_max(0, delay);
    seat->repeatDue = 0;
}

static const struct wl_keyboard_listener keyboard_listener = {
    .keymap = keymap, .enter = keyboard_enter, .leave = keyboard_leave,
    .key = keyboard_key, .modifiers = keyboard_mods, .repeat_info = keyboard_repeat
};

void popup_wl_repeat(RuneLinuxPopupGroup *group) {
    double t = now();
    for (Seat *s = group->wl->seats; s; s = s->next) {
        if (!s->repeatDue || s->repeatDue > t) continue;
        RuneLinuxPopup *popup = find(s, s->keyboardSurface);
        if (popup && s->rate) {
            deliver_key(s, popup, s->repeatKey, true, true);
            s->repeatDue = t + 1000.0 / s->rate;
        } else s->repeatDue = 0;
    }
}

int32_t rune_linux_popups_repeat_wait(const RuneLinuxPopupGroup *group) {
    if (!group || !group->wl) return INT32_MAX;
    double t = now(), wait = INT32_MAX;
    for (Seat *s = group->wl->seats; s; s = s->next)
        if (s->repeatDue) wait = fmin(wait, ceil(s->repeatDue - t));
    return (int32_t)fmax(0, wait);
}

bool popup_wl_keyboard(const RuneLinuxPopupGroup *group) {
    for (Seat *s = group->wl->seats; s; s = s->next) if (find(s, s->keyboardSurface)) return true;
    return false;
}

static void update_inputs(Seat *s, uint32_t caps) {
    struct wl_seat *seat = s->seat;
    if ((caps & WL_SEAT_CAPABILITY_POINTER) && !s->pointer) {
        s->pointer = wl_seat_get_pointer(seat);
        if (s->pointer) wl_pointer_add_listener(s->pointer, &pointer_listener, s);
    } else if (!(caps & WL_SEAT_CAPABILITY_POINTER) && s->pointer) {
        pointer_leave(s, s->pointer, 0, s->pointerSurface);
        if (!s->group->wl->display_dead && wl_pointer_get_version(s->pointer) >= 3) wl_pointer_release(s->pointer);
        else wl_pointer_destroy(s->pointer);
        memset(s->capture, 0, sizeof s->capture);
        s->pointer = NULL;
    }
    if ((caps & WL_SEAT_CAPABILITY_KEYBOARD) && !s->keyboard) {
        s->keyboard = wl_seat_get_keyboard(seat);
        if (s->keyboard) wl_keyboard_add_listener(s->keyboard, &keyboard_listener, s);
    } else if (!(caps & WL_SEAT_CAPABILITY_KEYBOARD) && s->keyboard) {
        keyboard_leave(s, s->keyboard, 0, s->keyboardSurface);
        if (!s->group->wl->display_dead && wl_keyboard_get_version(s->keyboard) >= 3) wl_keyboard_release(s->keyboard);
        else wl_keyboard_destroy(s->keyboard);
        free_keys(s);
        s->keyboard = NULL;
    }
    if ((caps & WL_SEAT_CAPABILITY_TOUCH) && !s->touch) {
        s->touch = wl_seat_get_touch(seat);
        if (s->touch) wl_touch_add_listener(s->touch, &touch_listener, s);
    } else if (!(caps & WL_SEAT_CAPABILITY_TOUCH) && s->touch) {
        touch_cancel(s, s->touch);
        if (!s->group->wl->display_dead && wl_touch_get_version(s->touch) >= 3) wl_touch_release(s->touch);
        else wl_touch_destroy(s->touch);
        s->touch = NULL;
    }
}

static void capabilities(void *data, struct wl_seat *seat, uint32_t caps) {
    Seat *s = data;
    popup_wl_observe(s->group, RuneSerialCapabilities, s->name, 0, caps, false);
    s->capabilities = caps;
    update_inputs(s, s->group->wl->inputs_active ? caps : 0);
}

void popup_wl_sync_inputs(RuneLinuxPopupGroup *group) {
    // A serial observer is an independent consumer. Keep parent activation
    // history even when its last popup closes, then release unused proxies.
    bool active = !group->wl->display_dead && (group->first || group->wl->serial_observer);
    if (group->wl->inputs_active == active) return;
    group->wl->inputs_active = active;
    for (Seat *s = group->wl->seats; s; s = s->next)
        update_inputs(s, active ? s->capabilities : 0);
}

static void name_changed(void *data, struct wl_seat *seat, const char *name) {}

void popup_wl_seat(RuneLinuxPopupGroup *group, uint32_t name, uint32_t version) {
    Seat *s = calloc(1, sizeof *s);
    if (!s) return;
#ifdef WL_POINTER_AXIS_VALUE120_SINCE_VERSION
    const uint32_t maxVersion = 8;
#else
    const uint32_t maxVersion = 5;
#endif
    s->seat = wl_registry_bind(group->wl->registry, name, &wl_seat_interface, SDL_min(version, maxVersion));
    if (!s->seat) { free(s); return; }
    s->keymapFd = -1;
    s->name = name;
    s->group = group;
    s->next = group->wl->seats;
    group->wl->seats = s;
    popup_wl_observe(group, RuneSerialSeatAdded, name, 0, 0, false);
    static const struct wl_seat_listener listener = { capabilities, name_changed };
    wl_seat_add_listener(s->seat, &listener, s);
}

void popup_wl_seat_removed(RuneLinuxPopupGroup *group, uint32_t name) {
    Seat **link = &group->wl->seats;
    while (*link && (*link)->name != name) link = &(*link)->next;
    if (!*link) return;
    Seat *seat = *link;
    *link = seat->next;
    if (!popup_wl_alive(group->wl)) {
        free_keys(seat);
        free(seat);
        return;
    }
    capabilities(seat, seat->seat, 0);
    if (!group->wl->display_dead && wl_seat_get_version(seat->seat) >= 5) wl_seat_release(seat->seat);
    else wl_seat_destroy(seat->seat);
    popup_wl_observe(group, RuneSerialSeatRemoved, name, 0, 0, false);
    if (group->latest.seat == name) group->latest.generation = 0;
    free(seat);
}

void popup_wl_seat_close(RuneLinuxPopupGroup *group) {
    while (group->wl->seats) popup_wl_seat_removed(group, group->wl->seats->name);
}

void popup_wl_forget_surface(RuneLinuxPopupGroup *group, struct wl_surface *surface) {
    for (Seat *s = group->wl->seats; s; s = s->next) {
        if (s->pointerSurface == surface) {
            s->pointerSurface = NULL;
            s->pointerID = 0;
            s->hasAxisSource = s->axisActive = false;
            memset(s->axis, 0, sizeof s->axis);
        }
        if (s->keyboardSurface == surface) keyboard_leave(s, s->keyboard, 0, surface);
    }
}

void popup_wl_seat_forget(RuneLinuxPopup *popup) {
    struct wl_surface *surface = popup->wl->surface;
    if (surface) {
        popup_wl_surface_destroyed(popup->group, surface, popup_wl_id(surface));
        if (!popup->group->wl->serial_observer) popup_wl_forget_surface(popup->group, surface);
    }
    for (Seat *s = popup->group->wl->seats; s; s = s->next) {
        for (size_t i = 1; i < SDL_arraysize(s->capture); ++i)
            if (s->capture[i].target == popup) s->capture[i].target = NULL;
        for (unsigned i = 0; i < SDL_arraysize(s->contact); ++i)
            if (s->contact[i].target == popup) s->contact[i].target = NULL;
    }
}
#endif

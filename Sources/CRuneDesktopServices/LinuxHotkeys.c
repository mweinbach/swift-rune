#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneDesktopHotkeys.h"
#include <errno.h>
#include <linux/input-event-codes.h>
#include <poll.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <sys/uio.h>
#include <unistd.h>
#include <xcb/xcb.h>
#include <xcb/xcbext.h>

/* A held chord fires PRESSED once and, when it wants release events, RELEASED once after
   its real KeyRelease settles (upstream b95c7652a x11.rs / x11_repeat.rs). Raw key
   transitions for modifier double-press come from XInput2 XI_RawKeyPress/Release selected
   lazily on every root. XInput2 is spoken through xcb's generic request API, so no extra
   library is linked. */
#define XI_SELECT_EVENTS 46
#define XI_QUERY_VERSION 47
#define XI_RAW_KEY_PRESS 13
#define XI_RAW_KEY_RELEASE 14
#define XI_ALL_MASTER_DEVICES 1
#define XI_KEY_REPEAT (1u << 16)
/* How long a KeyRelease waits for the KeyPress that would make it half of an autorepeat pair. */
#define REPEAT_FLUSH_MS 5

static xcb_extension_t xinput_extension = {"XInputExtension", 0};

/* Wire layout of XI_RawKeyPress/XI_RawKeyRelease as xcb delivers generic events. */
typedef struct {
    uint8_t response_type, extension;
    uint16_t sequence;
    uint32_t length;
    uint16_t event_type, deviceid;
    uint32_t time, detail;
    uint16_t sourceid, valuators_len;
    uint32_t flags;
    uint8_t pad[4];
    uint32_t full_sequence;
} RawKeyEvent;

typedef struct {
    xcb_window_t root;
    uint16_t modifiers;
} Grab;

typedef struct Binding {
    struct Binding *next;
    uint32_t id;
    xcb_keycode_t code;
    bool wants_release;
    size_t count;
    Grab grabs[];
} Binding;

typedef struct {
    xcb_connection_t *connection;
    pthread_t listener;
    pthread_mutex_t lock;
    int wake;
    atomic_bool stopping;
    atomic_bool free_on_exit;
    Binding *bindings;
    RuneHotkeySink sink;
    RuneHotkeyPhaseSink phase_sink;
    void *context;
    /* Guarded by lock. */
    RuneHotkeyModifierSink modifier_sink;
    void *modifier_context;
    bool raw_selected;
    uint8_t xi_opcode;
    /* Keycode -> keysym reported to the modifier sink (see load_keysyms). */
    xcb_keysym_t keysyms[256];
} Manager;

/* Linux Xorg and Xwayland expose evdev scancodes offset by 8. Like the Rune
   shortcut syntax, these names identify physical US positions across layouts. */
static xcb_keycode_t physical_code(const char *name) {
    static const uint8_t letters[] = {
        KEY_A, KEY_B, KEY_C, KEY_D, KEY_E, KEY_F, KEY_G, KEY_H, KEY_I, KEY_J,
        KEY_K, KEY_L, KEY_M, KEY_N, KEY_O, KEY_P, KEY_Q, KEY_R, KEY_S, KEY_T,
        KEY_U, KEY_V, KEY_W, KEY_X, KEY_Y, KEY_Z
    };
    static const uint8_t digits[] = {KEY_0, KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9};
    static const struct { const char *name; uint8_t code; } named[] = {
        {"escape", KEY_ESC}, {"enter", KEY_ENTER}, {"space", KEY_SPACE}, {"tab", KEY_TAB},
        {"backspace", KEY_BACKSPACE}, {"delete", KEY_DELETE}, {"insert", KEY_INSERT},
        {"home", KEY_HOME}, {"end", KEY_END}, {"pageup", KEY_PAGEUP}, {"pagedown", KEY_PAGEDOWN},
        {"left", KEY_LEFT}, {"right", KEY_RIGHT}, {"up", KEY_UP}, {"down", KEY_DOWN},
        {"minus", KEY_MINUS}, {"equal", KEY_EQUAL}, {"comma", KEY_COMMA}, {"period", KEY_DOT},
        {"slash", KEY_SLASH}, {"semicolon", KEY_SEMICOLON}, {"quote", KEY_APOSTROPHE},
        {"bracketleft", KEY_LEFTBRACE}, {"bracketright", KEY_RIGHTBRACE}, {"backslash", KEY_BACKSLASH},
        {"backquote", KEY_GRAVE}, {"printscreen", KEY_SYSRQ},
    };
    if (!name || !name[0]) return 0;
    if (name[1] == '\0') {
        if (name[0] >= 'a' && name[0] <= 'z') return letters[name[0] - 'a'] + 8;
        if (name[0] >= '0' && name[0] <= '9') return digits[name[0] - '0'] + 8;
    }
    if (name[0] == 'f' && name[1] >= '1' && name[1] <= '9') {
        int n = name[1] - '0';
        if (name[2]) {
            if (name[2] < '0' || name[2] > '9' || name[3]) return 0;
            n = n * 10 + name[2] - '0';
        }
        if (n <= 10) return KEY_F1 + n - 1 + 8;
        if (n <= 12) return KEY_F11 + n - 11 + 8;
        if (n <= 24) return KEY_F13 + n - 13 + 8;
        return 0;
    }
    for (size_t i = 0; i < sizeof(named) / sizeof(named[0]); i++)
        if (strcmp(named[i].name, name) == 0) return named[i].code + 8;
    return 0;
}

static int lock_modifiers(xcb_connection_t *connection, unsigned *mask) {
    const xcb_setup_t *setup = xcb_get_setup(connection);
    xcb_get_keyboard_mapping_cookie_t keyboard_request = xcb_get_keyboard_mapping(
        connection, setup->min_keycode, setup->max_keycode - setup->min_keycode + 1);
    xcb_get_modifier_mapping_cookie_t modifiers_request = xcb_get_modifier_mapping(connection);
    xcb_get_keyboard_mapping_reply_t *keyboard = xcb_get_keyboard_mapping_reply(connection, keyboard_request, NULL);
    xcb_get_modifier_mapping_reply_t *modifiers = xcb_get_modifier_mapping_reply(connection, modifiers_request, NULL);
    bool success = keyboard && modifiers;
    if (success) {
        const xcb_keysym_t *symbols = xcb_get_keyboard_mapping_keysyms(keyboard);
        const xcb_keycode_t *codes = xcb_get_modifier_mapping_keycodes(modifiers);
        *mask = XCB_MOD_MASK_LOCK;
        for (int mod = 0; mod < 8; mod++) {
            for (int key = 0; key < modifiers->keycodes_per_modifier; key++) {
                int code = codes[mod * modifiers->keycodes_per_modifier + key];
                if (code < setup->min_keycode || code > setup->max_keycode) continue;
                int start = (code - setup->min_keycode) * keyboard->keysyms_per_keycode;
                for (int i = 0; i < keyboard->keysyms_per_keycode; i++) {
                    xcb_keysym_t symbol = symbols[start + i];
                    if (symbol == 0xff7f || symbol == 0xff14) /* Num_Lock, Scroll_Lock */
                        *mask |= 1u << mod;
                }
            }
        }
    }
    free(keyboard);
    free(modifiers);
    return success ? RUNE_HOTKEY_OK : RUNE_HOTKEY_FAILED;
}

static void wake_listener(Manager *manager) {
    uint64_t one = 1;
    while (write(manager->wake, &one, sizeof(one)) < 0 && errno == EINTR) {}
}

static void destroy(Manager *manager) {
    /* Closing the private connection releases every remaining grab and XI2 selection. */
    xcb_disconnect(manager->connection);
    close(manager->wake);
    while (manager->bindings) {
        Binding *next = manager->bindings->next;
        free(manager->bindings);
        manager->bindings = next;
    }
    pthread_mutex_destroy(&manager->lock);
    free(manager);
}

/* Autorepeat filter (x11_repeat.rs). Without detectable autorepeat the server sends each
   repeat as a KeyRelease and a KeyPress sharing a timestamp; with it, as KeyPresses with no
   release between. Only the first press of a hold fires, and a release is held back until
   the next event or the flush deadline shows no repeat follows it. Releasing the grab's
   first key also returns all other release events to their original windows. */
typedef struct {
    xcb_keycode_t keys[256];
    size_t count;
    bool awaiting;
    xcb_keycode_t released;
    xcb_timestamp_t released_at;
} Held;

typedef struct {
    size_t count;
    bool press[2];
    xcb_keycode_t code[2];
    xcb_timestamp_t time[2];
} Effects;

static bool holds(const Held *held, xcb_keycode_t code) {
    for (size_t i = 0; i < held->count; i++)
        if (held->keys[i] == code) return true;
    return false;
}

static void push_effect(Effects *effects, bool press, xcb_keycode_t code, xcb_timestamp_t time) {
    if (effects->count >= 2) return;
    effects->press[effects->count] = press;
    effects->code[effects->count] = code;
    effects->time[effects->count] = time;
    effects->count++;
}

/* The buffered release was real: emit it and forget the key (and, for the grab's first
   key, every key pressed during the grab). */
static void settle(Held *held, Effects *effects) {
    if (!held->awaiting) return;
    held->awaiting = false;
    xcb_keycode_t released = held->released;
    if (holds(held, released)) push_effect(effects, false, released, held->released_at);
    if (held->count && held->keys[0] == released) {
        held->count = 0;
        return;
    }
    size_t kept = 0;
    for (size_t i = 0; i < held->count; i++)
        if (held->keys[i] != released) held->keys[kept++] = held->keys[i];
    held->count = kept;
}

static Effects step_press(Held *held, xcb_keycode_t code, xcb_timestamp_t time) {
    Effects effects = {0};
    /* A release with this press's own timestamp is the repeat itself: the key stayed down. */
    if (held->awaiting && held->released == code && held->released_at == time) {
        held->awaiting = false;
        return effects;
    }
    settle(held, &effects);
    if (holds(held, code)) return effects;
    if (held->count < sizeof(held->keys) / sizeof(held->keys[0])) held->keys[held->count++] = code;
    push_effect(&effects, true, code, time);
    return effects;
}

static Effects step_release(Held *held, xcb_keycode_t code, xcb_timestamp_t time) {
    Effects effects = {0};
    settle(held, &effects);
    held->awaiting = true;
    held->released = code;
    held->released_at = time;
    return effects;
}

static Effects step_flush(Held *held) {
    Effects effects = {0};
    settle(held, &effects);
    return effects;
}

/* Legacy managers only ever see presses. */
static void emit(Manager *manager, uint32_t id, uint8_t phase) {
    if (manager->phase_sink) manager->phase_sink(manager->context, id, phase, NULL);
    else if (phase == RUNE_HOTKEY_PRESSED) manager->sink(manager->context, id, NULL);
}

/* Chords whose PRESSED fired, by keycode, awaiting their settled release. */
typedef struct {
    bool down[256];
    bool wants_release[256];
    uint32_t id[256];
} Active;

static bool find_binding(Manager *manager, xcb_keycode_t code, xcb_window_t root, uint16_t state,
                         uint32_t *id, bool *wants_release) {
    bool found = false;
    pthread_mutex_lock(&manager->lock);
    for (Binding *binding = manager->bindings; binding && !found; binding = binding->next) {
        if (binding->code != code) continue;
        for (size_t i = 0; i < binding->count; i++) {
            Grab grab = binding->grabs[i];
            if (grab.root == root && grab.modifiers == (state & 0xff)) {
                *id = binding->id;
                *wants_release = binding->wants_release;
                found = true;
                break;
            }
        }
    }
    pthread_mutex_unlock(&manager->lock);
    return found;
}

/* `press` is the KeyPress that produced `effects`, or NULL for a release or flush. */
static void dispatch_grabbed(Manager *manager, Active *active, Effects effects, const xcb_key_press_event_t *press) {
    for (size_t n = 0; n < effects.count; n++) {
        xcb_keycode_t code = effects.code[n];
        if (!effects.press[n]) {
            if (active->down[code]) {
                active->down[code] = false;
                if (active->wants_release[code]) emit(manager, active->id[code], RUNE_HOTKEY_RELEASED);
            }
            continue;
        }
        uint32_t id = 0;
        bool wants_release = false;
        if (press && find_binding(manager, code, press->root, press->state, &id, &wants_release)) {
            active->down[code] = true;
            active->wants_release[code] = wants_release;
            active->id[code] = id;
            emit(manager, id, RUNE_HOTKEY_PRESSED);
        }
    }
}

static void dispatch_raw(Manager *manager, Effects effects) {
    xcb_keysym_t symbols[2] = {0, 0};
    pthread_mutex_lock(&manager->lock);
    RuneHotkeyModifierSink sink = manager->modifier_sink;
    void *context = manager->modifier_context;
    for (size_t n = 0; n < effects.count; n++) symbols[n] = manager->keysyms[effects.code[n]];
    pthread_mutex_unlock(&manager->lock);
    if (!sink) return;
    for (size_t n = 0; n < effects.count; n++)
        sink(context, symbols[n], effects.press[n] ? 1 : 0, effects.time[n]);
}

/* The modifier sink reports keysyms so Swift needs no keyboard mapping: the row's first
   physical modifier keysym (Shift_L 0xffe1 ... Super_R 0xffec, any level, as upstream
   x11_modifier_keycodes), else its level-0 keysym. Called with lock held. */
static void load_keysyms(Manager *manager) {
    xcb_connection_t *connection = manager->connection;
    const xcb_setup_t *setup = xcb_get_setup(connection);
    memset(manager->keysyms, 0, sizeof(manager->keysyms));
    if (!setup || setup->max_keycode < setup->min_keycode) return;
    xcb_get_keyboard_mapping_reply_t *keyboard = xcb_get_keyboard_mapping_reply(connection,
        xcb_get_keyboard_mapping(connection, setup->min_keycode, setup->max_keycode - setup->min_keycode + 1), NULL);
    if (!keyboard) return;
    const xcb_keysym_t *symbols = xcb_get_keyboard_mapping_keysyms(keyboard);
    int length = xcb_get_keyboard_mapping_keysyms_length(keyboard);
    int per = keyboard->keysyms_per_keycode;
    for (int code = setup->min_keycode; per > 0 && code <= setup->max_keycode; code++) {
        int start = (code - setup->min_keycode) * per;
        if (start + per > length) break;
        xcb_keysym_t chosen = symbols[start];
        for (int i = 0; i < per; i++) {
            xcb_keysym_t symbol = symbols[start + i];
            if ((symbol >= 0xffe1 && symbol <= 0xffe4) || (symbol >= 0xffe9 && symbol <= 0xffec)) {
                chosen = symbol;
                break;
            }
        }
        manager->keysyms[code] = chosen;
    }
    free(keyboard);
}

/* Returns whether `event` is a raw key event, filtering it through `raw`. */
static bool handle_raw(Manager *manager, Held *raw, const xcb_generic_event_t *event) {
    const RawKeyEvent *key = (const RawKeyEvent *)event;
    pthread_mutex_lock(&manager->lock);
    bool selected = manager->raw_selected && manager->modifier_sink;
    uint8_t opcode = manager->xi_opcode;
    pthread_mutex_unlock(&manager->lock);
    if (!selected || key->extension != opcode) return false;
    if (key->event_type != XI_RAW_KEY_PRESS && key->event_type != XI_RAW_KEY_RELEASE) return false;
    if (key->detail > 255) return true;
    if (key->event_type == XI_RAW_KEY_PRESS) {
        if (key->flags & XI_KEY_REPEAT) return true;
        dispatch_raw(manager, step_press(raw, (xcb_keycode_t)key->detail, key->time));
    } else {
        dispatch_raw(manager, step_release(raw, (xcb_keycode_t)key->detail, key->time));
    }
    return true;
}

static void *listen_keys(void *opaque) {
    Manager *manager = opaque;
    struct pollfd descriptors[] = {
        {xcb_get_file_descriptor(manager->connection), POLLIN, 0},
        {manager->wake, POLLIN, 0}
    };
    Held grabbed = {0}, raw_keys = {0};
    Active pressed = {0};
    Held *held = &grabbed, *raw = &raw_keys;
    Active *active = &pressed;
    while (!atomic_load(&manager->stopping)) {
        xcb_generic_event_t *event;
        while (!atomic_load(&manager->stopping) && (event = xcb_poll_for_event(manager->connection))) {
            unsigned type = event->response_type & 0x7f;
            if (type == XCB_KEY_PRESS) {
                xcb_key_press_event_t *key = (xcb_key_press_event_t *)event;
                dispatch_grabbed(manager, active, step_press(held, key->detail, key->time), key);
            } else if (type == XCB_KEY_RELEASE) {
                xcb_key_release_event_t *key = (xcb_key_release_event_t *)event;
                dispatch_grabbed(manager, active, step_release(held, key->detail, key->time), NULL);
            } else if (type == XCB_GE_GENERIC) {
                handle_raw(manager, raw, event);
            } else if (type == XCB_MAPPING_NOTIFY) {
                xcb_mapping_notify_event_t *mapping = (xcb_mapping_notify_event_t *)event;
                pthread_mutex_lock(&manager->lock);
                if (mapping->request == XCB_MAPPING_KEYBOARD && manager->raw_selected) load_keysyms(manager);
                pthread_mutex_unlock(&manager->lock);
            }
            free(event);
        }
        if (atomic_load(&manager->stopping) || xcb_connection_has_error(manager->connection)) break;
        pthread_mutex_lock(&manager->lock);
        bool raw_enabled = manager->modifier_sink != NULL;
        pthread_mutex_unlock(&manager->lock);
        if (!raw_enabled) memset(raw, 0, sizeof(*raw));
        int timeout = held->awaiting || raw->awaiting ? REPEAT_FLUSH_MS : -1;
        int result = poll(descriptors, 2, timeout);
        if (result < 0 && errno == EINTR) continue;
        if (result < 0 || descriptors[0].revents & (POLLERR | POLLHUP | POLLNVAL)) break;
        if (result == 0) {
            /* No repeat KeyPress followed within the window, so buffered releases are real. */
            dispatch_grabbed(manager, active, step_flush(held), NULL);
            dispatch_raw(manager, step_flush(raw));
            continue;
        }
        if (descriptors[1].revents & POLLIN) {
            uint64_t count;
            while (read(manager->wake, &count, sizeof(count)) < 0 && errno == EINTR) {}
        }
    }
    if (atomic_load(&manager->free_on_exit)) destroy(manager);
    return NULL;
}

static void *open_manager(RuneHotkeySink sink, RuneHotkeyPhaseSink phase_sink, void *context, int *status) {
    if (status) *status = RUNE_HOTKEY_FAILED;
    if (!sink && !phase_sink) return NULL;
    Manager *manager = calloc(1, sizeof(*manager));
    if (!manager) return NULL;
    manager->connection = xcb_connect(NULL, NULL);
    if (xcb_connection_has_error(manager->connection)) {
        xcb_disconnect(manager->connection);
        free(manager);
        if (status) *status = RUNE_HOTKEY_UNSUPPORTED;
        return NULL;
    }
    manager->sink = sink;
    manager->phase_sink = phase_sink;
    manager->context = context;
    atomic_init(&manager->stopping, false);
    atomic_init(&manager->free_on_exit, false);
    manager->wake = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
    if (manager->wake < 0 || pthread_mutex_init(&manager->lock, NULL) != 0) {
        if (manager->wake >= 0) close(manager->wake);
        xcb_disconnect(manager->connection);
        free(manager);
        return NULL;
    }
    if (pthread_create(&manager->listener, NULL, listen_keys, manager) != 0) {
        destroy(manager);
        return NULL;
    }
    if (status) *status = RUNE_HOTKEY_OK;
    return manager;
}

void *rune_x11_hotkeys_open(RuneHotkeySink sink, void *context, int *status) {
    if (!sink) {
        if (status) *status = RUNE_HOTKEY_FAILED;
        return NULL;
    }
    return open_manager(sink, NULL, context, status);
}

void *rune_x11_hotkeys_open_phased(RuneHotkeyPhaseSink sink, void *context, int *status) {
    if (!sink) {
        if (status) *status = RUNE_HOTKEY_FAILED;
        return NULL;
    }
    return open_manager(NULL, sink, context, status);
}

static int release_grabs(Manager *manager, const Binding *binding) {
    int result = RUNE_HOTKEY_OK;
    for (size_t i = 0; i < binding->count; i++) {
        Grab grab = binding->grabs[i];
        xcb_generic_error_t *error = xcb_request_check(manager->connection,
            xcb_ungrab_key_checked(manager->connection, binding->code, grab.root, grab.modifiers));
        if (error) result = RUNE_HOTKEY_FAILED;
        free(error);
    }
    return xcb_connection_has_error(manager->connection) ? RUNE_HOTKEY_FAILED : result;
}

static int register_key(Manager *manager, uint32_t id, xcb_keycode_t code, unsigned base, bool wants_release) {
    const xcb_setup_t *setup = xcb_get_setup(manager->connection);
    if (!setup || xcb_connection_has_error(manager->connection)) return RUNE_HOTKEY_FAILED;
    if (code < setup->min_keycode || code > setup->max_keycode) return RUNE_HOTKEY_INVALID;
    unsigned lock_mask;
    int result = lock_modifiers(manager->connection, &lock_mask);
    if (result != RUNE_HOTKEY_OK) return result;
    lock_mask &= ~base;
    unsigned variants[256];
    size_t count = 0;
    /* Iterate subsets in ascending order, grabbing the exact chord first. */
    for (unsigned subset = 0; subset < 256; subset++)
        if (!(subset & ~lock_mask)) variants[count++] = base | subset;
    for (Binding *existing = manager->bindings; existing; existing = existing->next) {
        if (existing->id == id) return RUNE_HOTKEY_CONFLICT;
        if (existing->code == code)
            for (size_t i = 0; i < existing->count; i++)
                for (size_t n = 0; n < count; n++)
                    if (existing->grabs[i].modifiers == variants[n]) return RUNE_HOTKEY_CONFLICT;
    }

    size_t total = xcb_setup_roots_length(setup) * count;
    Binding *binding = calloc(1, sizeof(*binding) + total * sizeof(Grab));
    if (!binding) return RUNE_HOTKEY_FAILED;
    binding->id = id;
    binding->code = code;
    binding->wants_release = wants_release;
    for (xcb_screen_iterator_t screen = xcb_setup_roots_iterator(setup); screen.rem; xcb_screen_next(&screen)) {
        for (size_t i = 0; i < count; i++) {
            xcb_window_t root = screen.data->root;
            xcb_generic_error_t *error = xcb_request_check(manager->connection,
                xcb_grab_key_checked(manager->connection, false, root, variants[i], code,
                                     XCB_GRAB_MODE_ASYNC, XCB_GRAB_MODE_ASYNC));
            if (error || xcb_connection_has_error(manager->connection)) {
                result = error && error->error_code == XCB_ACCESS ? RUNE_HOTKEY_CONFLICT : RUNE_HOTKEY_FAILED;
                free(error);
                release_grabs(manager, binding);
                free(binding);
                return result;
            }
            binding->grabs[binding->count++] = (Grab){root, variants[i]};
        }
    }
    binding->next = manager->bindings;
    manager->bindings = binding;
    return RUNE_HOTKEY_OK;
}

int rune_x11_hotkeys_register_ex(void *opaque, uint32_t id, uint8_t mods, const char *name, uint8_t wants_release) {
    Manager *manager = opaque;
    xcb_keycode_t code = physical_code(name);
    if (!manager || !code || (mods & ~15u)) return RUNE_HOTKEY_INVALID;
    unsigned base = 0;
    if (mods & 1) base |= XCB_MOD_MASK_CONTROL;
    if (mods & 2) base |= XCB_MOD_MASK_1;
    if (mods & 4) base |= XCB_MOD_MASK_SHIFT;
    if (mods & 8) base |= XCB_MOD_MASK_4;
    pthread_mutex_lock(&manager->lock);
    int status = register_key(manager, id, code, base, wants_release != 0);
    pthread_mutex_unlock(&manager->lock);
    /* A synchronous X reply can also queue input on the private connection. */
    wake_listener(manager);
    return status;
}

int rune_x11_hotkeys_register(void *opaque, uint32_t id, uint8_t mods, const char *name) {
    return rune_x11_hotkeys_register_ex(opaque, id, mods, name, 0);
}

/* Selects (or clears) XI_RawKeyPress/XI_RawKeyRelease for all master devices on every root.
   XI 2.1+ semantics deliver raw events regardless of grabs. Called with lock held. */
static int select_raw_keys(Manager *manager, bool enabled) {
    if (manager->raw_selected == enabled) return RUNE_HOTKEY_OK;
    xcb_connection_t *connection = manager->connection;
    if (xcb_connection_has_error(connection)) return RUNE_HOTKEY_FAILED;
    if (enabled) {
        /* xcb_send_request shuts the connection down for an absent extension, so check first. */
        const xcb_query_extension_reply_t *extension = xcb_get_extension_data(connection, &xinput_extension);
        if (!extension || !extension->present) return RUNE_HOTKEY_UNSUPPORTED;
        manager->xi_opcode = extension->major_opcode;
        struct {
            uint8_t major_opcode, minor_opcode;
            uint16_t length;
            uint16_t major_version, minor_version;
        } query = {0, XI_QUERY_VERSION, 0, 2, 2};
        struct iovec parts[4];
        parts[2].iov_base = &query;
        parts[2].iov_len = sizeof(query);
        parts[3].iov_base = NULL;
        parts[3].iov_len = 0;
        xcb_protocol_request_t request = {.count = 2, .ext = &xinput_extension, .opcode = XI_QUERY_VERSION, .isvoid = 0};
        unsigned int sequence = xcb_send_request(connection, XCB_REQUEST_CHECKED, parts + 2, &request);
        xcb_generic_error_t *error = NULL;
        uint8_t *reply = sequence ? xcb_wait_for_reply(connection, sequence, &error) : NULL;
        uint16_t major_version = 0;
        if (reply) memcpy(&major_version, reply + 8, sizeof(major_version));
        free(reply);
        free(error);
        if (xcb_connection_has_error(connection)) return RUNE_HOTKEY_FAILED;
        if (major_version < 2) return RUNE_HOTKEY_UNSUPPORTED;
    }
    const xcb_setup_t *setup = xcb_get_setup(connection);
    int result = RUNE_HOTKEY_OK;
    for (xcb_screen_iterator_t screen = xcb_setup_roots_iterator(setup); screen.rem; xcb_screen_next(&screen)) {
        struct {
            uint8_t major_opcode, minor_opcode;
            uint16_t length;
            xcb_window_t window;
            uint16_t num_mask;
            uint8_t pad[2];
            uint16_t deviceid, mask_len;
            uint32_t mask;
        } selection = {0, XI_SELECT_EVENTS, 0, screen.data->root, 1, {0, 0}, XI_ALL_MASTER_DEVICES,
                       enabled ? 1 : 0, (1u << XI_RAW_KEY_PRESS) | (1u << XI_RAW_KEY_RELEASE)};
        struct iovec parts[4];
        parts[2].iov_base = &selection;
        /* An empty mask (mask_len 0, no mask word) clears the selection. */
        parts[2].iov_len = enabled ? sizeof(selection) : sizeof(selection) - sizeof(selection.mask);
        parts[3].iov_base = NULL;
        parts[3].iov_len = 0;
        xcb_protocol_request_t request = {.count = 2, .ext = &xinput_extension, .opcode = XI_SELECT_EVENTS, .isvoid = 1};
        xcb_void_cookie_t cookie = {xcb_send_request(connection, XCB_REQUEST_CHECKED, parts + 2, &request)};
        xcb_generic_error_t *error = cookie.sequence ? xcb_request_check(connection, cookie) : NULL;
        if (!cookie.sequence || error) result = enabled ? RUNE_HOTKEY_UNSUPPORTED : RUNE_HOTKEY_FAILED;
        free(error);
        if (result != RUNE_HOTKEY_OK) break;
    }
    if (xcb_connection_has_error(connection)) result = RUNE_HOTKEY_FAILED;
    if (result == RUNE_HOTKEY_OK) {
        manager->raw_selected = enabled;
        if (enabled) load_keysyms(manager);
    } else if (enabled) {
        /* Undo a partial selection; the sink stays unset either way. */
        manager->raw_selected = true;
        select_raw_keys(manager, false);
        manager->raw_selected = false;
    }
    return result;
}

int rune_x11_hotkeys_set_modifier_sink(void *opaque, RuneHotkeyModifierSink sink, void *context) {
    Manager *manager = opaque;
    if (!manager) return RUNE_HOTKEY_FAILED;
    pthread_mutex_lock(&manager->lock);
    int status = select_raw_keys(manager, sink != NULL);
    if (status == RUNE_HOTKEY_OK && sink) {
        manager->modifier_sink = sink;
        manager->modifier_context = context;
    } else if (!sink || !manager->raw_selected) {
        manager->modifier_sink = NULL;
        manager->modifier_context = NULL;
    }
    pthread_mutex_unlock(&manager->lock);
    /* Synchronous replies can queue input on the private connection. */
    wake_listener(manager);
    return status;
}

int rune_x11_hotkeys_unregister(void *opaque, uint32_t id) {
    Manager *manager = opaque;
    if (!manager) return RUNE_HOTKEY_UNKNOWN_ID;
    int status = RUNE_HOTKEY_UNKNOWN_ID;
    pthread_mutex_lock(&manager->lock);
    for (Binding **link = &manager->bindings; *link; link = &(*link)->next) {
        Binding *binding = *link;
        if (binding->id == id) {
            status = release_grabs(manager, binding);
            if (status == RUNE_HOTKEY_OK) {
                *link = binding->next;
                free(binding);
            }
            break;
        }
    }
    pthread_mutex_unlock(&manager->lock);
    wake_listener(manager);
    return status;
}

void rune_x11_hotkeys_close(void *opaque) {
    Manager *manager = opaque;
    if (!manager) return;
    bool self = pthread_equal(manager->listener, pthread_self());
    if (self) atomic_store(&manager->free_on_exit, true);
    atomic_store(&manager->stopping, true);
    wake_listener(manager);
    if (self) {
        pthread_detach(manager->listener);
    } else {
        pthread_join(manager->listener, NULL);
        destroy(manager);
    }
}
#endif

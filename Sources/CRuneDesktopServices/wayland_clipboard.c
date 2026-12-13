#if defined(__linux__) && !defined(__ANDROID__)
#define _GNU_SOURCE
#include "RuneLinuxWayland.h"
#include "wayland_clipboard.h"
#include "RuneClipboardWatch.h"
#include "wayland_primary.h"
#include "wayland_pointer.h"
#include "wayland_wheel.h"
#include "wayland_drag.h"
#include "wayland_payload.h"
#include "services_internal.h"
#include "wayland_file_drop.h"
#include <SDL_syswm.h>
#include <SDL.h>
#include <SDL_clipboard.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>
#include <glib.h>
#include <linux/input-event-codes.h>
#include <limits.h>
#include <stdatomic.h>
#include <sys/stat.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <sys/mman.h>
#include <unistd.h>

#define TOKEN_PREFIX "application/x-rune-selection-"
static int (*native_wheel_scope)(void);
void rune_desktop_linux_set_wheel_scope(int (*is_collecting)(void)) { native_wheel_scope = is_collecting; }
struct RuneWaylandBoard;
struct Source {
    struct RuneWaylandBoard *board;
    struct wl_data_source *proxy;
    GHashTable *formats; /* MIME -> GBytes, shared with asynchronous sends */
    char *token;
};
struct Offer {
    struct wl_data_offer *proxy;
    RuneWaylandPayloadChannel *payload;
    GPtrArray *formats;
    uint32_t action, actions;
    int has_actions;
};
struct WheelReceipt {
    struct wl_surface *surface;
    struct WaylandWheelFrame frame;
    gint64 received;
};
struct ActivationInput {
    bool recorded;
    uint32_t serial;
};
struct RuneWaylandBoard {
    struct wl_display *display; /* borrowed from SDL or GTK */
    uint64_t display_generation;
    bool overlay, dead, watching;
    /* A button or key release can offer a selection, but it cannot start
       a drag. Never revive an older event after this input leaves. */
    enum { SERIAL_NONE, SERIAL_KEY, SERIAL_POINTER, SERIAL_TOUCH } input;
    struct wl_surface *input_focus;
    struct wl_event_queue *queue;
    struct wl_registry *registry;
    struct wl_compositor *compositor;
    struct wl_shm *shm;
    struct wl_seat *seat;
    uint32_t seat_id;
    GHashTable *activation_inputs; /* live layer wl_surface -> ActivationInput */
    struct wl_keyboard *keyboard;
    int keymap_fd;
    uint32_t keymap_size, layout_group;
    struct xkb_state *key_state;
    struct wl_pointer *pointer, *wheel_pointer;
    struct RuneWaylandPointer controls;
    struct wl_surface *wheel_focus;
    struct WheelAxes wheel;
    bool wheel_active;
    wl_fixed_t wheel_x, wheel_y;
    GQueue wheels;
    struct wl_touch *touch;
    struct wl_data_device_manager *manager;
    struct wl_data_device *device;
    struct RuneWaylandPrimary *primary;
    struct RunePrimaryGlobals primary_globals;
    struct Offer *selection, *drag, *foreign_drop;
    uint32_t drop_window;
    GList *offers;
    struct Source *source;
    struct RuneWaylandDropStatus target;
    struct wl_surface *pointer_focus, *pointer_origin, *touch_origin;
    uint32_t pointer_serial, pointer_button, touch_serial;
    struct wl_surface *keyboard_focus;
    uint32_t keyboard_serial;
    wl_fixed_t pointer_x, pointer_y;
    int32_t touch_id;
    uint32_t serial;
    int64_t revision;
};

/* Selection ownership, drag initiation and app activation have different
   serial lifetimes. Keep only activation intent here: a key/button *press*,
   keyboard enter or touch down on this exact mapped surface. A later button
   release must not replace the serial or clear it before the action runs. */
static void record_activation(struct RuneWaylandBoard *b, struct wl_surface *surface, uint32_t serial) {
    if (!surface || !b->activation_inputs || !b->seat_id) return;
    struct ActivationInput *input = g_hash_table_lookup(b->activation_inputs, surface);
    if (input) *input = (struct ActivationInput){true, serial};
}

void rune_wayland_board_activation_watch(struct RuneWaylandBoard *b, void *surface, int enabled) {
    if (!surface || !b || !b->overlay) return;
    if (!enabled) {
        if (b->activation_inputs) g_hash_table_remove(b->activation_inputs, surface);
        return;
    }
    if (!b->activation_inputs)
        b->activation_inputs = g_hash_table_new_full(g_direct_hash, g_direct_equal, NULL, g_free);
    if (!g_hash_table_contains(b->activation_inputs, surface))
        g_hash_table_insert(b->activation_inputs, surface, g_new0(struct ActivationInput, 1));
}

void *rune_wayland_board_activation_input(struct RuneWaylandBoard *b, void *surface, uint32_t *serial) {
    if (!surface || !serial || rune_wayland_board_dead(b) || !b->activation_inputs) return NULL;
    /* GDK has already read events for the shared display. Deliver any
       additional seat callbacks but never read or round-trip for a token. */
    if (wl_display_dispatch_queue_pending(b->display, b->queue) < 0 || !b->seat_id) return NULL;
    struct ActivationInput *input = g_hash_table_lookup(b->activation_inputs, surface);
    if (!input || !input->recorded) return NULL;
    *serial = input->serial;
    return b->seat;
}

/* Tickets survive display teardown. A delayed secret expiry belonging to
   a previous owner must never clear a new SDL or GTK board. */
static _Atomic uint64_t wayland_revisions = UINT64_C(1) << 60;
static int64_t changed(struct RuneWaylandBoard *board) {
    board->revision = (int64_t)atomic_fetch_add_explicit(&wayland_revisions, 1, memory_order_relaxed);
    return board->revision;
}
static int ready_fd(int fd, short events, gint64 deadline) {
    struct pollfd f = {fd, events, 0};
    for (;;) {
        gint64 remaining = (deadline - g_get_monotonic_time() + 999) / 1000;
        if (remaining <= 0) return 0;
        int n = poll(&f, 1, (int)remaining);
        if (n >= 0) return n && !(f.revents & POLLNVAL);
        if (errno != EINTR) return 0;
    }
}
/* Shared by clipboard and PRIMARY transfers. A client can issue any
   number of send requests without draining the returned pipes. */
static gint selection_writers;
enum { MAX_SELECTION_WRITERS = 8 };
struct Transfer {
    int fd;
    GBytes *bytes;
    RuneMimeOutput *provider;
    struct RuneWaylandWriters *writers;
};
static void release_transfer(struct Transfer *job) {
    close(job->fd);
    if (job->bytes) g_bytes_unref(job->bytes);
    rune_mime_release_provider(job->provider);
    if (!job->writers) g_atomic_int_add(&selection_writers, -1);
    else if (g_atomic_int_dec_and_test(&job->writers->refs)) g_free(job->writers);
    g_free(job);
}
static int cancelled(const struct Transfer *job) {
    return job->writers && g_atomic_int_get(&job->writers->cancelled);
}
static gpointer send_bytes(gpointer data) {
    struct Transfer *job = data;
    sigset_t blocked;
    sigemptyset(&blocked); sigaddset(&blocked, SIGPIPE);
    pthread_sigmask(SIG_BLOCK, &blocked, NULL);
    if (cancelled(job)) { release_transfer(job); return NULL; }
    gsize size = 0;
    const uint8_t *bytes = job->provider
        ? rune_mime_resolve(job->provider, &size)
        : g_bytes_get_data(job->bytes, &size);
    size_t offset = 0;
    int flags = fcntl(job->fd, F_GETFL);
    if (flags != -1 && fcntl(job->fd, F_SETFL, flags | O_NONBLOCK) == 0) {
        gint64 deadline = g_get_monotonic_time() + 5000000;
        while (offset < size && !cancelled(job) && ready_fd(job->fd, POLLOUT, deadline)) {
            ssize_t sent = write(job->fd, bytes + offset, size - offset);
            if (sent > 0) offset += (size_t)sent;
            else if (!sent || (errno != EINTR && errno != EAGAIN)) break;
        }
    }
    release_transfer(job);
    return NULL;
}
static void source_target(void *data, struct wl_data_source *proxy, const char *type) {
    (void)data; (void)proxy; (void)type;
}
static void start_transfer(struct Transfer *job) {
    GThread *thread = g_thread_try_new("rune-transfer", send_bytes, job, NULL);
    if (thread) g_thread_unref(thread);
    else release_transfer(job);
}
void rune_wayland_send_drag(int fd, const struct RuneMimeEntry *entry, struct RuneWaylandWriters *writers) {
    /* Only this host thread starts writers. The initial ref belongs to the drag. */
    if (!entry || !writers || g_atomic_int_get(&writers->refs) > 8) { close(fd); return; }
    struct Transfer *job = g_new0(struct Transfer, 1);
    job->fd = fd;
    if (entry->provider) job->provider = rune_mime_retain_provider(entry->provider);
    else job->bytes = g_bytes_new(entry->bytes, entry->length);
    g_atomic_int_inc(&writers->refs);
    job->writers = writers;
    start_transfer(job);
}
void rune_wayland_stop_writers(struct RuneWaylandWriters *writers) {
    if (!writers) return;
    g_atomic_int_set(&writers->cancelled, 1);
    if (g_atomic_int_dec_and_test(&writers->refs)) g_free(writers);
}
/* A small write to a nonblocking pipe is all-or-nothing up to PIPE_BUF.
   Avoid starting a transfer worker for ordinary text, without swallowing
   an unrelated pending SIGPIPE or changing the process signal policy. */
static int send_immediate(int fd, GBytes *bytes) {
    gsize size;
    const void *payload = g_bytes_get_data(bytes, &size);
    if (!size) return 1;
    struct stat mode;
    if (size > PIPE_BUF || fstat(fd, &mode) < 0 || !S_ISFIFO(mode.st_mode)) return 0;
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) return 0;
    sigset_t block, original, pending;
    sigemptyset(&block);
    sigaddset(&block, SIGPIPE);
    if (pthread_sigmask(SIG_BLOCK, &block, &original)) return 0;
    int previously_pending = sigpending(&pending) || sigismember(&pending, SIGPIPE);
    ssize_t sent;
    do { sent = write(fd, payload, size); } while (sent < 0 && errno == EINTR);
    int error = sent < 0 ? errno : 0;
    if (error == EPIPE && !previously_pending) {
        const struct timespec zero = {0};
        while (sigtimedwait(&block, NULL, &zero) == -1 && errno == EINTR) {}
    }
    pthread_sigmask(SIG_SETMASK, &original, NULL);
    return error != EAGAIN && error != EWOULDBLOCK;
}
void rune_wayland_send_bytes(int fd, GBytes *bytes) {
    if (!bytes || send_immediate(fd, bytes)) { close(fd); return; }
    if (g_atomic_int_add(&selection_writers, 1) >= MAX_SELECTION_WRITERS) {
        g_atomic_int_add(&selection_writers, -1);
        close(fd);
        return;
    }
    struct Transfer *job = g_new0(struct Transfer, 1);
    job->fd = fd; job->bytes = g_bytes_ref(bytes);
    start_transfer(job);
}
static void source_send(void *data, struct wl_data_source *proxy, const char *type, int32_t fd) {
    (void)proxy;
    struct Source *source = data;
    rune_wayland_send_bytes(fd, g_hash_table_lookup(source->formats, type));
}
static void free_source(struct Source *src) {
    if (!src) return;
    if (src->proxy && rune_linux_wayland_display_matches(src->board->display, src->board->display_generation)) {
        if (src->board->dead) wl_proxy_destroy((struct wl_proxy *)src->proxy);
        else wl_data_source_destroy(src->proxy);
    }
    g_hash_table_unref(src->formats);
    g_free(src->token);
    g_free(src);
}
static void source_cancelled(void *data, struct wl_data_source *proxy) {
    (void)proxy;
    struct Source *src = data;
    if (src->board->source == src) { src->board->source = NULL; changed(src->board); }
    free_source(src);
}
static const struct wl_data_source_listener source_events = {
    .target = source_target, .send = source_send, .cancelled = source_cancelled
};
static void offer_type(void *data, struct wl_data_offer *proxy, const char *type) {
    (void)proxy;
    struct Offer *offer = data;
    /* Writers add a text alias, a secret hint and an ownership token in
       addition to the public MIME entries. */
    if (offer && offer->formats->len < RUNE_CLIPBOARD_TYPES + 3 && strlen(type) <= 1024)
        g_ptr_array_add(offer->formats, g_strdup(type));
}
static void offer_action(void *data, struct wl_data_offer *proxy, uint32_t action) {
    struct Offer *offer = data;
    if (offer && offer->payload) rune_wayland_payload_action(offer->payload, proxy, action);
    else if (offer) offer->action = action;
    else rune_wayland_drop_action(proxy, action, 0);
}
static void offer_actions(void *data, struct wl_data_offer *proxy, uint32_t actions) {
    if (data) {
        struct Offer *offer = data;
        offer->has_actions = 1;
        offer->actions = actions;
    } else rune_wayland_drop_action(proxy, actions, 1);
}
static const struct wl_data_offer_listener offer_events = {
    .offer = offer_type, .source_actions = offer_actions, .action = offer_action
};
static void free_offer(struct RuneWaylandBoard *b, struct Offer *offer) {
    if (!offer) return;
    b->offers = g_list_remove(b->offers, offer);
    if (offer->proxy && rune_linux_wayland_display_matches(b->display, b->display_generation)) {
        if (b->dead) wl_proxy_destroy((struct wl_proxy *)offer->proxy);
        else wl_data_offer_destroy(offer->proxy);
    }
    g_ptr_array_unref(offer->formats);
    g_free(offer);
}
static void got_offer(void *data, struct wl_data_device *device, struct wl_data_offer *proxy) {
    (void)device;
    struct RuneWaylandBoard *b = data;
    struct Offer *offer = g_new0(struct Offer, 1);
    offer->proxy = proxy; offer->formats = g_ptr_array_new_with_free_func(g_free);
    b->offers = g_list_prepend(b->offers, offer);
    wl_data_offer_add_listener(proxy, &offer_events, offer);
}
static void drag_enter(void *data, struct wl_data_device *device, uint32_t serial, struct wl_surface *surface,
                       wl_fixed_t x, wl_fixed_t y, struct wl_data_offer *proxy) {
    (void)device;
    struct RuneWaylandBoard *b = data;
    rune_wayland_drop_leave(b->drop_window);
    rune_wayland_payload_leave(b->target.payload);
    b->drop_window = 0;
    free_offer(b, b->foreign_drop);
    b->foreign_drop = NULL;
    free_offer(b, b->drag);
    b->drag = proxy ? wl_data_offer_get_user_data(proxy) : NULL;
    /* GTK owns drag destinations on this display. Never accept an offer
       or set drag actions on our parallel clipboard-only data device. */
    if (b->overlay) return;
    b->target.over_local = rune_wayland_window_id(surface) != 0;
    if (b->drag) {
        if (rune_wayland_payload_enter(b->target.payload, surface, serial, proxy,
                                       b->drag->formats, b->drag->action,
                                       wl_fixed_to_double(x), wl_fixed_to_double(y))) {
            /* Keep the listener's offer metadata until leave. The private
               channel now owns the proxy, including its action callback. */
            b->drag->payload = b->target.payload;
            b->drag->proxy = NULL;
            return;
        }
        b->drop_window = rune_wayland_drop_enter(surface, proxy, b->display, serial,
            !b->target.active || b->target.within_app, b->drag->formats, b->drag->has_actions,
            b->drag->actions, b->drag->action, wl_fixed_to_double(x), wl_fixed_to_double(y));
        if (b->drop_window) {
            /* The window owns the proxy past drag_leave until the pipe and
               any asynchronous Ask choice have settled. */
            b->drag->proxy = NULL;
            wl_data_offer_set_user_data(proxy, NULL);
        }
    }
}
static void drag_leave(void *data, struct wl_data_device *device) {
    (void)device;
    struct RuneWaylandBoard *b = data;
    free_offer(b, b->drag);
    b->drag = NULL;
    b->target.over_local = 0;
    rune_wayland_drop_leave(b->drop_window);
    rune_wayland_payload_leave(b->target.payload);
    b->drop_window = 0;
}
static void drag_motion(void *d, struct wl_data_device *p, uint32_t t, wl_fixed_t x, wl_fixed_t y) {
    (void)p; (void)t;
    struct RuneWaylandBoard *b = d;
    rune_wayland_payload_motion(b->target.payload, wl_fixed_to_double(x), wl_fixed_to_double(y));
    rune_wayland_drop_motion(b->drop_window, wl_fixed_to_double(x), wl_fixed_to_double(y));
}
static void drag_drop(void *d, struct wl_data_device *p) {
    (void)p;
    struct RuneWaylandBoard *b = d;
    if (rune_wayland_payload_drop(b->target.payload) || (b->drag && b->drag->payload)) return;
    if (b->drop_window) {
        ++b->target.local_drops;
        rune_wayland_drop_receive(b->drop_window);
    } else if (b->drag) {
        /* Destroying a sibling surface's parallel offer on leave can cancel
           its transfer on wlroots. Retain until the next enter. */
        b->foreign_drop = b->drag;
        b->drag = NULL;
    }
}
static int is_own(const struct RuneWaylandBoard *b) {
    return b->selection && b->source &&
        g_ptr_array_find_with_equal_func(b->selection->formats, b->source->token, g_str_equal, NULL);
}
static void new_selection(void *data, struct wl_data_device *device, struct wl_data_offer *proxy) {
    (void)device;
    struct RuneWaylandBoard *b = data;
    free_offer(b, b->selection);
    b->selection = proxy ? wl_data_offer_get_user_data(proxy) : NULL;
    /* Losing keyboard focus withdraws our offer but doesn't cancel our source. */
    if (!b->source || (b->selection && !is_own(b))) changed(b);
    rune_clipboard_watch_focused_selection(b->seat_id, proxy != NULL);
}
static const struct wl_data_device_listener device_events = {
    .data_offer = got_offer, .enter = drag_enter, .leave = drag_leave,
    .motion = drag_motion, .drop = drag_drop, .selection = new_selection
};

/* A second binding to SDL's seat receives the same input serials without
   taking over the host's keyboard, pointer, drag, or text input listeners. */
static void keymap(void *d, struct wl_keyboard *k, uint32_t f, int32_t fd, uint32_t n) {
    (void)k;
    struct RuneWaylandBoard *b = d;
    if (b->keymap_fd >= 0) close(b->keymap_fd);
    g_clear_pointer(&b->key_state, xkb_state_unref);
    b->keymap_fd = -1;
    if (f == WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1 && n > 1) {
        b->keymap_fd = fd;
        b->keymap_size = n;
    } else { close(fd); }
}
static void key_enter(void *d, struct wl_keyboard *k, uint32_t s, struct wl_surface *w, struct wl_array *keys) {
    (void)k; (void)keys;
    struct RuneWaylandBoard *b = d;
    /* SDL also accepts an enter serial for programmatic copies. The
       focused overlay path waits for a real key, button or touch. */
    if (!b->overlay) { b->serial = s; b->input = SERIAL_KEY; b->input_focus = w; }
    b->keyboard_focus = w; b->keyboard_serial = 0;
    record_activation(b, w, s);
}
static void key_leave(void *d, struct wl_keyboard *k, uint32_t s, struct wl_surface *w) {
    (void)k; (void)s; (void)w;
    struct RuneWaylandBoard *b = d;
    if (b->input == SERIAL_KEY && (!b->input_focus || b->input_focus == w)) b->serial = 0;
    if (!b->keyboard_focus || b->keyboard_focus == w) {
        b->keyboard_focus = NULL; b->keyboard_serial = 0;
    }
}
static void key_press(void *d, struct wl_keyboard *k, uint32_t s, uint32_t t, uint32_t key, uint32_t state) {
    (void)k; (void)t;
    struct RuneWaylandBoard *b = d;
    b->serial = s; b->input = SERIAL_KEY; b->input_focus = b->keyboard_focus;
    b->keyboard_serial = state == WL_KEYBOARD_KEY_STATE_PRESSED ? s : 0;
    if (state == WL_KEYBOARD_KEY_STATE_PRESSED) record_activation(b, b->keyboard_focus, s);
    if (!b->overlay && key == KEY_ESC && state == WL_KEYBOARD_KEY_STATE_PRESSED)
        rune_wayland_drag_escape(&b->target);
}
static void modifiers(void *d, struct wl_keyboard *k, uint32_t s, uint32_t a, uint32_t b, uint32_t c, uint32_t g) {
    (void)k; (void)s; (void)a; (void)b; (void)c;
    ((struct RuneWaylandBoard *)d)->layout_group = g;
}
static void repeat_info(void *data, struct wl_keyboard *keyboard, int32_t rate, int32_t delay) {
    (void)data; (void)keyboard; (void)rate; (void)delay;
}
static const struct wl_keyboard_listener key_events = {
    .keymap = keymap, .enter = key_enter, .leave = key_leave, .key = key_press, .modifiers = modifiers,
    .repeat_info = repeat_info
};
static int SDLCALL count_presses(void *data, SDL_Event *event) {
    if (event->type == SDL_MOUSEBUTTONDOWN && event->button.button == SDL_BUTTON_LEFT &&
        event->button.which != SDL_TOUCH_MOUSEID)
        SDL_AtomicAdd(&((struct RuneWaylandBoard *)data)->target.left_presses, 1);
    return 1;
}
static void pointer_enter(void *d, struct wl_pointer *p, uint32_t s, struct wl_surface *w, wl_fixed_t x, wl_fixed_t y) {
    struct RuneWaylandBoard *b = d;
    if (p == b->wheel_pointer) {
        b->wheel_focus = w; b->wheel_x = x; b->wheel_y = y;
        return;
    }
    b->controls.focus = w; b->controls.pointer_enter_serial = s;
    b->pointer_focus = w; b->pointer_x = x; b->pointer_y = y;
}
static void pointer_leave(void *d, struct wl_pointer *p, uint32_t s, struct wl_surface *w) {
    (void)s; (void)w;
    struct RuneWaylandBoard *b = d;
    if (p == b->wheel_pointer) {
        b->wheel_focus = NULL; b->wheel_active = false; b->wheel = (struct WheelAxes){0};
        return;
    }
    if (b->input == SERIAL_POINTER && (!b->input_focus || b->input_focus == w)) b->serial = 0;
    if (b->pointer_focus && b->pointer_focus != w) return;
    b->controls.focus = NULL; b->controls.pointer_enter_serial = 0;
    b->pointer_focus = NULL; b->pointer_serial = 0;
}
static void pointer_motion(void *d, struct wl_pointer *p, uint32_t t, wl_fixed_t x, wl_fixed_t y) {
    (void)t;
    struct RuneWaylandBoard *b = d;
    if (p == b->wheel_pointer) { b->wheel_x = x; b->wheel_y = y; return; }
    b->pointer_x = x; b->pointer_y = y;
}
static void pointer_button(void *d, struct wl_pointer *p, uint32_t s, uint32_t t, uint32_t v, uint32_t st) {
    (void)t;
    struct RuneWaylandBoard *b = d;
    if (p == b->wheel_pointer) return;
    b->serial = s; b->input = SERIAL_POINTER; b->input_focus = b->pointer_focus;
    if (st == WL_POINTER_BUTTON_STATE_PRESSED) record_activation(b, b->pointer_focus, s);
    if (b->overlay) return;
    if (st == WL_POINTER_BUTTON_STATE_PRESSED && v == BTN_LEFT && b->target.recover_left_press) {
        /* Wayland consumes the release ending a drag. SDL2 can keep that
           button down internally and discard the *next* physical press.
           Give SDL its own queue first, then deliver the observed seat press
           only when SDL has skipped it. No action is generated on drag end. */
        b->target.recover_left_press = 0;
        SDL_PumpEvents();
        uint32_t window = rune_wayland_window_id(b->pointer_focus);
        if (window && SDL_AtomicGet(&b->target.left_presses) == b->target.last_left_press) {
            SDL_Event event = {0};
            event.type = SDL_MOUSEBUTTONDOWN; event.button.windowID = window;
            event.button.state = SDL_PRESSED; event.button.button = SDL_BUTTON_LEFT;
            event.button.clicks = 1;
            event.button.x = wl_fixed_to_int(b->pointer_x); event.button.y = wl_fixed_to_int(b->pointer_y);
            SDL_PushEvent(&event);
        }
    }
    if (st == WL_POINTER_BUTTON_STATE_PRESSED &&
        (!b->pointer_serial || (b->pointer_serial == b->target.consumed_serial && v == b->pointer_button))) {
        b->pointer_serial = s; b->pointer_button = v; b->pointer_origin = b->pointer_focus;
    } else if (st == WL_POINTER_BUTTON_STATE_RELEASED && v == b->pointer_button) {
        b->pointer_serial = 0;
    }
}
static void pointer_axis(void *d, struct wl_pointer *p, uint32_t t, uint32_t a, wl_fixed_t v) {
    (void)t;
    struct RuneWaylandBoard *b = d;
    if (p == b->wheel_pointer && a <= WL_POINTER_AXIS_HORIZONTAL_SCROLL) b->wheel.raw[a] += wl_fixed_to_double(v);
}
static void axis_source(void *d, struct wl_pointer *p, uint32_t source) {
    struct RuneWaylandBoard *b = d;
    if (p != b->wheel_pointer) return;
    struct WheelAxes *axes = &b->wheel;
    axes->source = source; axes->has_source = TRUE;
}
static void axis_discrete(void *d, struct wl_pointer *p, uint32_t a, int32_t value) {
    struct RuneWaylandBoard *b = d;
    if (p != b->wheel_pointer) return;
    if (a <= WL_POINTER_AXIS_HORIZONTAL_SCROLL) rune_wheel_add(&b->wheel.discrete[a], value);
}
#ifdef WL_POINTER_AXIS_VALUE120_SINCE_VERSION
static void axis_value120(void *d, struct wl_pointer *p, uint32_t a, int32_t value) {
    struct RuneWaylandBoard *b = d;
    if (p != b->wheel_pointer || a > WL_POINTER_AXIS_HORIZONTAL_SCROLL) return;
    rune_wheel_add(&b->wheel.value120[a], value);
}
#endif
static void axis_stop(void *d, struct wl_pointer *p, uint32_t time, uint32_t axis) {
    (void)time;
    struct RuneWaylandBoard *b = d;
    if (p == b->wheel_pointer && axis <= WL_POINTER_AXIS_HORIZONTAL_SCROLL) b->wheel.stopped[axis] = true;
}
static void expire_wheels(struct RuneWaylandBoard *b, gint64 now) {
    while (b->wheels.head && ((struct WheelReceipt *)b->wheels.head->data)->received < now - G_USEC_PER_SEC)
        g_free(g_queue_pop_head(&b->wheels));
}
static void pointer_frame(void *d, struct wl_pointer *p) {
    struct RuneWaylandBoard *b = d;
    if (p != b->wheel_pointer) return;
    struct WheelAxes axes = b->wheel;
    b->wheel = (struct WheelAxes){0};
    if (!native_wheel_scope || !native_wheel_scope()) return;
    if (!b->wheel_focus) return;
    const struct WaylandWheelFrame frame = rune_wheel_frame(axes, &b->wheel_active);
    if (!frame.unit) return;
    if (!frame.delta[0] && !frame.delta[1]) {
        /* SDL drops stop-only frames. Enqueue one with our native pump marker
           so the scrolling latch and momentum controller see the terminal phase. */
        uint32_t id = rune_wayland_window_id(b->wheel_focus);
        if (!id) return;
        SDL_Event event = {0};
        event.type = SDL_MOUSEWHEEL;
        event.wheel.windowID = id;
#if SDL_VERSION_ATLEAST(2, 26, 0)
        event.wheel.mouseX = wl_fixed_to_int(b->wheel_x);
        event.wheel.mouseY = wl_fixed_to_int(b->wheel_y);
#endif
        if (SDL_PushEvent(&event) != 1) return;
    }
    struct WheelReceipt *r = g_new(struct WheelReceipt, 1);
    r->surface = b->wheel_focus; r->frame = frame; r->received = g_get_monotonic_time();
    /* A caller can discard SDL events, for example after closing a window. */
    expire_wheels(b, r->received);
    g_queue_push_tail(&b->wheels, r);
}
int rune_wayland_board_wheel(struct RuneWaylandBoard *b, uint32_t window, float x, float y,
                             float *dx, float *dy, int *phase) {
    if (!b || !dx || !dy || !phase || g_queue_is_empty(&b->wheels)) return 0;
    SDL_Window *sdl = SDL_GetWindowFromID(window);
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (!sdl || !SDL_GetWindowWMInfo(sdl, &info) || info.subsystem != SDL_SYSWM_WAYLAND) return 0;
    expire_wheels(b, g_get_monotonic_time());
    for (GList *it = b->wheels.head; it; it = it->next) {
        struct WheelReceipt *r = it->data;
        if (r->surface != info.info.wl.surface || !rune_wheel_matches(r->frame, x, y)) continue;
        const struct WaylandWheelFrame frame = r->frame;
        g_queue_delete_link(&b->wheels, it);
        g_free(r);
        *dx = frame.delta[1]; *dy = frame.delta[0]; *phase = frame.phase;
        return frame.unit;
    }
    return 0;
}
static const struct wl_pointer_listener pointer_events = {
    .enter = pointer_enter, .leave = pointer_leave, .motion = pointer_motion, .button = pointer_button, .axis = pointer_axis,
    .frame = pointer_frame, .axis_source = axis_source, .axis_stop = axis_stop, .axis_discrete = axis_discrete,
#ifdef WL_POINTER_AXIS_VALUE120_SINCE_VERSION
    .axis_value120 = axis_value120
#endif
};
static void touch_down(void *d, struct wl_touch *p, uint32_t s, uint32_t t, struct wl_surface *w, int32_t id, wl_fixed_t x, wl_fixed_t y) {
    (void)p; (void)t; (void)x; (void)y;
    struct RuneWaylandBoard *b = d;
    b->serial = s; b->input = SERIAL_TOUCH; b->input_focus = w;
    record_activation(b, w, s);
    if (!b->touch_serial) {
        b->touch_serial = s; b->touch_origin = w; b->touch_id = id;
    }
}
static void touch_up(void *d, struct wl_touch *p, uint32_t s, uint32_t t, int32_t id) {
    (void)p; (void)t;
    struct RuneWaylandBoard *b = d;
    (void)s; /* Latest touch-down, not touch-up, authorizes the selection. */
    if (id == b->touch_id) b->touch_serial = 0;
}
static void touch_motion(void *d, struct wl_touch *p, uint32_t t, int32_t id, wl_fixed_t x, wl_fixed_t y) {
    (void)d; (void)p; (void)t; (void)id; (void)x; (void)y;
}
static void touch_noop(void *d, struct wl_touch *p) { (void)d; (void)p; }
static void touch_cancel(void *d, struct wl_touch *p) { (void)p; ((struct RuneWaylandBoard *)d)->touch_serial = 0; }
static void touch_shape(void *d, struct wl_touch *p, int32_t id, wl_fixed_t major, wl_fixed_t minor) {
    (void)d; (void)p; (void)id; (void)major; (void)minor;
}
static void touch_orientation(void *d, struct wl_touch *p, int32_t id, wl_fixed_t angle) {
    (void)d; (void)p; (void)id; (void)angle;
}
static const struct wl_touch_listener touch_events = {.down=touch_down, .up=touch_up, .motion=touch_motion, .frame=touch_noop,
    .cancel=touch_cancel, .shape=touch_shape, .orientation=touch_orientation};
static void capabilities(void *data, struct wl_seat *seat, uint32_t flags) {
    struct RuneWaylandBoard *b = data;
    if ((flags & WL_SEAT_CAPABILITY_KEYBOARD) && !b->keyboard) {
        b->keyboard = wl_seat_get_keyboard(seat); wl_keyboard_add_listener(b->keyboard, &key_events, b);
    } else if (!(flags & WL_SEAT_CAPABILITY_KEYBOARD) && b->keyboard) {
        if (b->input == SERIAL_KEY) b->serial = 0;
        wl_keyboard_release(b->keyboard); b->keyboard = NULL;
        b->keyboard_focus = NULL; b->keyboard_serial = 0;
    }
    if ((flags & WL_SEAT_CAPABILITY_POINTER) && !b->pointer) {
        b->pointer = wl_seat_get_pointer(seat); wl_pointer_add_listener(b->pointer, &pointer_events, b);
        /* The original pointer keeps clipboard and drag serials on the private
           service queue. Observe wheels on SDL's default queue to know which
           native pump actually delivered them, including when a host embeds Rune. */
        if (!b->overlay && native_wheel_scope && wl_seat_get_version(seat) >= WL_POINTER_FRAME_SINCE_VERSION) {
            struct wl_seat *wrapper = wl_proxy_create_wrapper(seat);
            if (wrapper) {
                wl_proxy_set_queue((struct wl_proxy *)wrapper, NULL);
                b->wheel_pointer = wl_seat_get_pointer(wrapper);
                wl_proxy_wrapper_destroy(wrapper);
                if (b->wheel_pointer) wl_pointer_add_listener(b->wheel_pointer, &pointer_events, b);
            }
        }
    } else if (!(flags & WL_SEAT_CAPABILITY_POINTER) && b->pointer) {
        if (b->input == SERIAL_POINTER) b->serial = 0;
        b->wheel = (struct WheelAxes){0};
        if (b->wheel_pointer) { wl_pointer_release(b->wheel_pointer); b->wheel_pointer = NULL; }
        b->wheel_focus = NULL; b->wheel_active = false;
        rune_pointer_reset(&b->controls);
        wl_pointer_release(b->pointer); b->pointer = NULL; b->pointer_focus = NULL; b->pointer_serial = 0;
    }
    if ((flags & WL_SEAT_CAPABILITY_TOUCH) && !b->touch) {
        b->touch = wl_seat_get_touch(seat); wl_touch_add_listener(b->touch, &touch_events, b);
    } else if (!(flags & WL_SEAT_CAPABILITY_TOUCH) && b->touch) {
        if (b->input == SERIAL_TOUCH) b->serial = 0;
        wl_touch_release(b->touch); b->touch = NULL; b->touch_serial = 0;
    }
}
static void seat_name(void *d, struct wl_seat *s, const char *n) { (void)d; (void)s; (void)n; }
static const struct wl_seat_listener seat_events = {.capabilities = capabilities, .name = seat_name};
static void global(void *data, struct wl_registry *registry, uint32_t name, const char *type, uint32_t version) {
    struct RuneWaylandBoard *b = data;
    rune_wayland_primary_global(&b->primary_globals, name, type, version);
    if (!b->overlay) rune_pointer_global(&b->controls, registry, name, type, version);
    if (!strcmp(type, "wl_seat") && !b->seat && version >= 3) {
#ifdef WL_POINTER_AXIS_VALUE120_SINCE_VERSION
        const unsigned supported = WL_POINTER_AXIS_VALUE120_SINCE_VERSION;
#else
        const unsigned supported = WL_POINTER_FRAME_SINCE_VERSION;
#endif
        b->seat_id = name;
        b->seat = wl_registry_bind(registry, name, &wl_seat_interface, MIN(version, supported));
        wl_seat_add_listener(b->seat, &seat_events, b);
    } else if (!strcmp(type, "wl_data_device_manager") && !b->manager && version >= 2) {
        b->manager = wl_registry_bind(registry, name, &wl_data_device_manager_interface, MIN(version, 3u));
    } else if (!b->overlay && !strcmp(type, "wl_compositor") && !b->compositor) {
        uint32_t supported = MIN(5u, (uint32_t)wl_compositor_interface.version);
        b->compositor = wl_registry_bind(registry, name, &wl_compositor_interface, MIN(version, supported));
    } else if (!b->overlay && !strcmp(type, "wl_shm") && !b->shm) {
        b->shm = wl_registry_bind(registry, name, &wl_shm_interface, 1);
    }
}
static void removed(void *d, struct wl_registry *r, uint32_t name) {
    (void)r;
    struct RuneWaylandBoard *b = d;
    rune_pointer_remove(&b->controls, name);
    if (name == b->seat_id) {
        b->serial = 0;
        b->seat_id = 0;
        if (b->activation_inputs) g_hash_table_remove_all(b->activation_inputs);
        rune_pointer_reset(&b->controls);
        rune_wayland_payload_seat_removed(b->target.payload);
    }
}
static const struct wl_registry_listener registry_events = {.global = global, .global_remove = removed};
static struct RuneWaylandBoard *open_display(struct wl_display *display, bool overlay) {
    if (!display || wl_display_get_error(display)) return NULL;
    struct RuneWaylandBoard *b = g_new0(struct RuneWaylandBoard, 1);
    b->keymap_fd = -1;
    b->display = display;
    b->display_generation = rune_linux_wayland_bind_display(display);
    if (!b->display_generation) { g_free(b); return NULL; }
    b->overlay = overlay;
    changed(b);
    b->queue = wl_display_create_queue(b->display);
    if (!b->queue) goto failed;
    struct wl_display *wrapper = wl_proxy_create_wrapper(b->display);
    if (!wrapper) goto failed;
    wl_proxy_set_queue((struct wl_proxy *)wrapper, b->queue);
    b->registry = wl_display_get_registry(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    if (!b->registry) goto failed;
    wl_registry_add_listener(b->registry, &registry_events, b);
    if (wl_display_roundtrip_queue(b->display, b->queue) < 0 || !b->seat) goto failed;
    if (b->manager) {
        b->device = wl_data_device_manager_get_data_device(b->manager, b->seat);
        if (!b->device) goto failed;
        wl_data_device_add_listener(b->device, &device_events, b);
    } else if (!overlay && !b->primary_globals.names[RUNE_PRIMARY_FOCUSED]) goto failed;
    /* A display bound just to host layer-shell clipboard writes never
       opens a data-control device. Bind PRIMARY on first use if needed. */
    if (!overlay || b->primary_globals.names[RUNE_PRIMARY_FOCUSED]) {
        b->primary = rune_wayland_primary_open(b->registry, b->seat, &b->primary_globals, b->display, b->queue);
    }
    if (wl_display_roundtrip_queue(b->display, b->queue) < 0) goto failed;
    if (!overlay) { SDL_AddEventWatch(count_presses, b); b->watching = true; }
    return b;
failed:
    rune_wayland_board_close(b);
    return NULL;
}
struct RuneWaylandBoard *rune_wayland_board_open(uint32_t id) {
    SDL_Window *window = SDL_GetWindowFromID(id);
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (!window || !SDL_GetWindowWMInfo(window, &info) || info.subsystem != SDL_SYSWM_WAYLAND) return NULL;
    return open_display(info.info.wl.display, false);
}
struct RuneWaylandBoard *rune_wayland_board_open_overlay(struct wl_display *display) {
    return open_display(display, true);
}

static void abandon(struct RuneWaylandBoard *b) {
    if (b->dead) return;
    b->dead = true;
    changed(b);
    free_source(b->source); b->source = NULL;
    rune_wayland_primary_abandon(b->primary, rune_linux_wayland_display_matches(b->display, b->display_generation));
    b->primary = NULL;
}
int rune_wayland_board_dead(struct RuneWaylandBoard *b) {
    if (b && !b->dead && (!rune_linux_wayland_display_matches(b->display, b->display_generation) || wl_display_get_error(b->display))) abandon(b);
    return !b || b->dead;
}
int rune_wayland_board_focused(struct RuneWaylandBoard *b) {
    return !rune_wayland_board_dead(b) && b->keyboard_focus != NULL;
}
int rune_wayland_board_can_write(struct RuneWaylandBoard *b) {
    return !rune_wayland_board_dead(b) && b->device && b->serial != 0;
}
int rune_wayland_board_owns(struct RuneWaylandBoard *b) {
    return !rune_wayland_board_dead(b) && b->source != NULL;
}
int rune_wayland_board_owns_primary(struct RuneWaylandBoard *b) {
    return !rune_wayland_board_dead(b) && rune_wayland_primary_owns(b->primary);
}
void rune_wayland_board_close(struct RuneWaylandBoard *b) {
    if (!b) return;
    g_clear_pointer(&b->activation_inputs, g_hash_table_unref);
    const bool alive = rune_linux_wayland_display_matches(b->display, b->display_generation);
    if (rune_wayland_board_dead(b) && alive) {
        /* The layer display is borrowed. Free libwayland client-side
           records only, never issue destroy/release calls on a dead fd. */
        if (b->device) wl_data_device_destroy(b->device);
        if (b->keyboard) wl_keyboard_destroy(b->keyboard);
        if (b->pointer) wl_pointer_destroy(b->pointer);
        if (b->touch) wl_touch_destroy(b->touch);
        b->device = NULL; b->keyboard = NULL; b->pointer = NULL; b->touch = NULL;
    }
    if (alive) rune_pointer_close(&b->controls);
    g_queue_clear_full(&b->wheels, g_free);
    if (alive && b->wheel_pointer) wl_pointer_release(b->wheel_pointer);
    if (b->watching) SDL_DelEventWatch(count_presses, b);
    if (b->keymap_fd >= 0) close(b->keymap_fd);
    xkb_state_unref(b->key_state);
    rune_wayland_primary_close(b->primary);
    rune_wayland_payload_close(b->target.payload);
    b->target.payload = NULL;
    if (!b->overlay) rune_wayland_drop_disconnect(b->display, b->display_generation);
    while (b->offers) free_offer(b, b->offers->data);
    free_source(b->source);
    if (!alive) { g_free(b); return; }
    if (b->device) wl_data_device_release(b->device);
    if (b->manager) wl_data_device_manager_destroy(b->manager);
    if (b->shm) wl_shm_destroy(b->shm);
    if (b->compositor) wl_compositor_destroy(b->compositor);
    if (b->keyboard) wl_keyboard_release(b->keyboard);
    if (b->pointer) wl_pointer_release(b->pointer);
    if (b->touch) wl_touch_release(b->touch);
    if (b->seat) wl_seat_destroy(b->seat);
    if (b->registry) wl_registry_destroy(b->registry);
    if (b->overlay && !b->dead) wl_display_flush(b->display);
    if (b->queue) wl_event_queue_destroy(b->queue);
    g_free(b);
}
void rune_wayland_board_pump(struct RuneWaylandBoard *b) {
    if (rune_wayland_board_dead(b)) return;
    if (!g_queue_is_empty(&b->wheels)) expire_wheels(b, g_get_monotonic_time());
    if (wl_display_dispatch_queue_pending(b->display, b->queue) < 0) { abandon(b); return; }
    /* Poll the shared fd before SDL's next frame. Reading delivers events
       to their respective queues and leaves SDL's callbacks to SDL. */
    if (wl_display_prepare_read_queue(b->display, b->queue) == 0) {
        struct pollfd fd = {wl_display_get_fd(b->display), POLLIN, 0};
        if (poll(&fd, 1, 0) > 0 && (fd.revents & (POLLIN | POLLHUP | POLLERR))) {
            if (wl_display_read_events(b->display) < 0 ||
                wl_display_dispatch_queue_pending(b->display, b->queue) < 0) {
                abandon(b); return;
            }
        } else {
            wl_display_cancel_read(b->display);
        }
    }
    if (!b->overlay) rune_wayland_payload_check_display(b->target.payload);
    else if (wl_display_flush(b->display) < 0 && errno != EAGAIN) abandon(b);
}
static struct wl_surface *pointer_surface(struct RuneWaylandBoard *b, uint32_t id, int *width, int *height) {
    SDL_Window *window = SDL_GetWindowFromID(id);
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (!window || !SDL_GetWindowWMInfo(window, &info) || info.subsystem != SDL_SYSWM_WAYLAND ||
        info.info.wl.display != b->display) return NULL;
    if (width && height) SDL_GetWindowSize(window, width, height);
    return info.info.wl.surface;
}
int rune_wayland_board_position(struct RuneWaylandBoard *b, uint32_t id, double x, double y) {
    if (!b) return -1;
    rune_wayland_board_pump(b);
    int width = 0, height = 0;
    struct wl_surface *surface = pointer_surface(b, id, &width, &height);
    if (!surface || !b->pointer) return -3;
    return rune_pointer_position(&b->controls, b->display, b->pointer, surface, x, y, width, height);
}
int rune_wayland_board_grab(struct RuneWaylandBoard *b, uint32_t id, int mode) {
    if (!b) return 0;
    if (mode) rune_wayland_board_pump(b);
    struct wl_surface *surface = mode ? pointer_surface(b, id, NULL, NULL) : NULL;
    return rune_pointer_grab(&b->controls, b->display, b->pointer, surface, id, mode);
}
int rune_wayland_board_motion(struct RuneWaylandBoard *b, uint32_t id, uint32_t type, RuneWaylandRelativeSink sink) {
    if (!b) return 0;
    struct wl_surface *surface = sink ? pointer_surface(b, id, NULL, NULL) : NULL;
    return rune_pointer_relative(&b->controls, b->display, b->pointer, surface, id, type, sink);
}

/* SDL2 reports physical RAlt in both US and German layouts. Resolve it
   against the active compositor group when an RAlt chord actually arrives. */
int rune_wayland_board_altgr(struct RuneWaylandBoard *b) {
    if (!b) return 0;
    rune_wayland_board_pump(b);
    if (!b->keyboard) return 0;
    if (b->keymap_fd >= 0) {
        void *bytes = mmap(NULL, b->keymap_size, PROT_READ, MAP_PRIVATE, b->keymap_fd, 0);
        close(b->keymap_fd);
        b->keymap_fd = -1;
        if (bytes != MAP_FAILED) {
            struct xkb_context *ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
            struct xkb_keymap *map = ctx ? xkb_keymap_new_from_buffer(ctx, bytes, b->keymap_size - 1,
                XKB_KEYMAP_FORMAT_TEXT_V1, XKB_KEYMAP_COMPILE_NO_FLAGS) : NULL;
            if (map) b->key_state = xkb_state_new(map);
            xkb_keymap_unref(map);
            xkb_context_unref(ctx);
            munmap(bytes, b->keymap_size);
        }
    }
    if (!b->key_state) return 0;
    struct xkb_keymap *map = xkb_state_get_keymap(b->key_state);
    xkb_keycode_t key = xkb_keymap_key_by_name(map, "RALT");
    if (key == XKB_KEYCODE_INVALID) return 0;
    xkb_state_update_mask(b->key_state, 0, 0, 0, 0, 0, b->layout_group);
    xkb_keysym_t sym = xkb_state_key_get_one_sym(b->key_state, key);
    return sym == XKB_KEY_ISO_Level3_Shift || sym == XKB_KEY_Mode_switch || sym == XKB_KEY_ISO_Level5_Shift;
}

int rune_wayland_board_drag_context(struct RuneWaylandBoard *b, uint32_t id,
                                    struct RuneWaylandDragContext *out) {
    if (!b || !b->manager || wl_data_device_manager_get_version(b->manager) < 3) return 0;
    return rune_wayland_board_payload_context(b, id, out);
}
int rune_wayland_board_payload_context(struct RuneWaylandBoard *b, uint32_t id,
                                      struct RuneWaylandDragContext *out) {
    if (!b || !out || !b->manager || !b->device || !b->seat) return 0;
    SDL_Window *window = SDL_GetWindowFromID(id);
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (!window || !SDL_GetWindowWMInfo(window, &info) || info.subsystem != SDL_SYSWM_WAYLAND ||
        info.info.wl.display != b->display || !info.info.wl.surface) return 0;
    rune_wayland_board_pump(b);
    struct wl_surface *origin = info.info.wl.surface;
    uint32_t serial = 0;
    if (b->pointer_serial && b->pointer_origin == origin) serial = b->pointer_serial;
    else if (b->touch_serial && b->touch_origin == origin) serial = b->touch_serial;
    int width = 0, pixels = 0;
    SDL_GetWindowSize(window, &width, NULL);
#if SDL_VERSION_ATLEAST(2, 26, 0)
    SDL_GetWindowSizeInPixels(window, &pixels, NULL);
#else
    if (SDL_GetWindowFlags(window) & SDL_WINDOW_OPENGL) SDL_GL_GetDrawableSize(window, &pixels, NULL);
#endif
    *out = (struct RuneWaylandDragContext){
        .display = b->display, .manager = b->manager, .device = b->device,
        .origin = origin, .serial = serial, .target = &b->target,
        .keyboard_serial = b->keyboard_focus == origin ? b->keyboard_serial : 0,
        .seat = b->seat,
        .compositor = b->compositor, .shm = b->shm,
        .scale = width > 0 && pixels > 0 ? MAX(1, (int)(((int64_t)pixels + width / 2) / width)) : 1,
        .left_pointer = serial && serial == b->pointer_serial && b->pointer_button == BTN_LEFT,
    };
    return 1;
}
int64_t rune_wayland_board_revision(struct RuneWaylandBoard *b) {
    rune_wayland_board_pump(b);
    return b->revision;
}
static void advertise(struct Source *s, const char *type, const uint8_t *bytes, size_t length) {
    if (g_hash_table_contains(s->formats, type)) return;
    g_hash_table_insert(s->formats, g_strdup(type), g_bytes_new(bytes, length));
    wl_data_source_offer(s->proxy, type);
}
int64_t rune_wayland_board_write(struct RuneWaylandBoard *b, const RuneMimeData *data, int concealed) {
    rune_wayland_board_pump(b);
    if (!rune_wayland_board_can_write(b) || !data->count) return -1;
    struct Source *s = g_new0(struct Source, 1);
    s->board = b;
    s->proxy = wl_data_device_manager_create_data_source(b->manager);
    if (!s->proxy) { g_free(s); return -1; }
    s->formats = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, (GDestroyNotify)g_bytes_unref);
    char *uuid = g_uuid_string_random();
    s->token = g_strconcat(TOKEN_PREFIX, uuid, NULL);
    g_free(uuid);
    wl_data_source_add_listener(s->proxy, &source_events, s);
    for (size_t i = 0; i < data->count; ++i) {
        const struct RuneMimeEntry *e = &data->entries[i];
        advertise(s, e->type, e->bytes, e->length);
        if (!strcmp(e->type, RUNE_PLAIN)) advertise(s, "text/plain", e->bytes, e->length);
    }
    advertise(s, s->token, NULL, 0);
    if (concealed) advertise(s, "x-kde-passwordManagerHint", (const uint8_t *)"secret", 6);
    struct Source *old = b->source;
    b->source = s;
    wl_data_device_set_selection(b->device, s->proxy, b->serial);
    free_source(old);
    /* Selection echoes are sent only to the keyboard-focused client.
       Pointer-only panels can own the selection without receiving one. */
    if (wl_display_roundtrip_queue(b->display, b->queue) < 0) { abandon(b); return -1; }
    if (b->source != s || (!b->overlay && b->keyboard_focus && !is_own(b))) {
        if (b->source == s) { b->source = NULL; free_source(s); }
        return -1;
    }
    return changed(b);
}
static GByteArray *read_pipe(int fd, size_t limit, gint64 deadline) {
    GByteArray *data = g_byte_array_new();
    int complete = 0;
    uint8_t buffer[16384];
    while (ready_fd(fd, POLLIN, deadline)) {
        ssize_t n = read(fd, buffer, sizeof(buffer));
        if (!n) { complete = 1; break; }
        if (n < 0) { if (errno == EINTR) continue; break; }
        if ((size_t)n > limit - data->len) break;
        g_byte_array_append(data, buffer, (guint)n);
    }
    close(fd);
    if (!complete) { g_byte_array_unref(data); return NULL; }
    return data;
}
static GByteArray *read_type(struct RuneWaylandBoard *b, const char *type, size_t limit, gint64 deadline) {
    int fds[2];
    if (pipe2(fds, O_CLOEXEC)) return NULL;
    wl_data_offer_receive(b->selection->proxy, type, fds[1]);
    close(fds[1]);
    wl_display_flush(b->display);
    return read_pipe(fds[0], limit, deadline);
}

struct PrimaryRead { int fd; RunePrimaryReply reply; void *context; };
static gpointer read_primary(gpointer queue) {
    for (;;) {
        struct PrimaryRead *read = g_async_queue_pop(queue);
        GByteArray *bytes = read_pipe(read->fd, RUNE_CLIPBOARD_LIMIT, g_get_monotonic_time() + 2000000);
        read->reply(read->context, bytes && bytes->len ? bytes->data : NULL, bytes ? bytes->len : 0);
        if (bytes) g_byte_array_unref(bytes);
        g_free(read);
    }
}

void rune_wayland_read_primary_fd(int fd, RunePrimaryReply reply, void *context) {
    /* Only the host thread queues reads. One worker keeps replies ordered even
       when the old owner is slow, without blocking the host or CLIPBOARD. */
    static GAsyncQueue *requests;
    if (!requests) {
        requests = g_async_queue_new();
        GThread *worker = g_thread_try_new("rune-primary", read_primary, requests, NULL);
        if (!worker) {
            g_clear_pointer(&requests, g_async_queue_unref);
            close(fd);
            reply(context, NULL, 0);
            return;
        }
        g_thread_unref(worker);
    }
    struct PrimaryRead *read = g_new(struct PrimaryRead, 1);
    *read = (struct PrimaryRead){fd, reply, context};
    g_async_queue_push(requests, read);
}

static void prepare_primary(struct RuneWaylandBoard *b) {
    rune_wayland_board_pump(b);
    if (!b->dead && b->overlay && !b->primary) {
        b->primary = rune_wayland_primary_open(b->registry, b->seat, &b->primary_globals, b->display, b->queue);
        if (b->primary && wl_display_roundtrip_queue(b->display, b->queue) < 0) abandon(b);
    }
}
int rune_wayland_board_offer_primary(struct RuneWaylandBoard *b, void *context,
                                      RunePrimaryProvide provide, RuneMimeDispose cancelled) {
    if (!b) return 0;
    prepare_primary(b);
    if (b->dead || !rune_wayland_primary_offer(b->primary, b->serial, context, provide, cancelled)) return 0;
    wl_display_flush(b->display);
    return 1;
}
void rune_wayland_board_serve_primary(struct RuneWaylandBoard *b) {
    if (!rune_wayland_board_dead(b)) rune_wayland_primary_serve(b->primary);
}
void rune_wayland_board_write_primary(struct RuneWaylandBoard *b, const uint8_t *bytes, size_t count) {
    prepare_primary(b);
    if (b->dead) return;
    rune_wayland_primary_write(b->primary, b->serial, bytes, count);
    wl_display_flush(b->display);
}

void rune_wayland_board_read_primary(struct RuneWaylandBoard *b, RunePrimaryReply reply, void *context) {
    prepare_primary(b);
    rune_wayland_primary_read(b->primary, b->display, reply, context);
}
void rune_wayland_board_read_primary_format(struct RuneWaylandBoard *b, const char *mime, RunePrimaryReply reply, void *context) {
    prepare_primary(b);
    rune_wayland_primary_read_format(b->primary, b->display, mime, reply, context);
}
void rune_wayland_board_read(struct RuneWaylandBoard *b, RuneMimeData *out) {
    if (rune_wayland_board_dead(b)) return;
    if (wl_display_roundtrip_queue(b->display, b->queue) < 0) { abandon(b); return; }
    /* A panel can be the source while another toolkit has keyboard focus.
       Resolving from our own source avoids blocking the only thread that
       could serve the other toolkit's synchronous pipe read. */
    if (b->source && !b->selection) {
        GHashTableIter iter;
        gpointer key, value;
        g_hash_table_iter_init(&iter, b->source->formats);
        while (g_hash_table_iter_next(&iter, &key, &value)) {
            const char *mime = key;
            if (g_str_has_prefix(mime, TOKEN_PREFIX)) continue;
            if (!strcmp(mime, "text/plain") || !strcmp(mime, "UTF8_STRING")) mime = RUNE_PLAIN;
            if (rune_mime_find(out, mime)) continue;
            gsize length;
            const uint8_t *bytes = g_bytes_get_data(value, &length);
            rune_mime_add(out, mime, bytes, length);
        }
        return;
    }
    gint64 deadline = g_get_monotonic_time() + 2000000;
    for (guint i = 0; b->selection && i < b->selection->formats->len; ++i) {
        const char *type = g_ptr_array_index(b->selection->formats, i);
        if (g_str_has_prefix(type, TOKEN_PREFIX)) continue;
        const char *mime = !strcmp(type, "text/plain") || !strcmp(type, "UTF8_STRING") ? RUNE_PLAIN : type;
        if (rune_mime_find(out, mime)) continue;
        if (is_own(b)) {
            GBytes *local = g_hash_table_lookup(b->source->formats, type);
            if (local) {
                gsize length;
                const void *bytes = g_bytes_get_data(local, &length);
                rune_mime_add(out, mime, bytes, length);
            }
        } else {
            GByteArray *data = read_type(b, type, RUNE_CLIPBOARD_LIMIT - out->total, deadline);
            if (data) {
                if (data->len || !strcmp(mime, RUNE_CONCEALED))
                    rune_mime_add(out, mime, data->data, data->len);
                g_byte_array_unref(data);
            }
            if (g_get_monotonic_time() >= deadline) break;
        }
    }
    /* Some compositors invalidate every offer except the first device the
       toolkit bound. SDL still owns that text offer on such compositors. */
    if (!b->overlay && !rune_mime_find(out, RUNE_PLAIN) && SDL_HasClipboardText()) {
        /* SDL2 gives the owning client less than one frame to serve each
           pipe. A busy process may miss that first request. */
        for (int attempt = 0; attempt < 4; ++attempt) {
            SDL_ClearError();
            char *text = SDL_GetClipboardText();
            int retry = text && !*text && !strcmp(SDL_GetError(), "Pipe timeout");
            if (text && !retry)
                rune_mime_add(out, RUNE_PLAIN, (const uint8_t *)text, strlen(text));
            SDL_free(text);
            if (!retry) break;
        }
    }
}
int rune_wayland_board_clear(struct RuneWaylandBoard *b, int64_t expected) {
    if (rune_wayland_board_dead(b)) return 0;
    if (wl_display_roundtrip_queue(b->display, b->queue) < 0) { abandon(b); return 0; }
    if (expected >= 0 && (!b->source || b->revision != expected)) return 0;
    if (b->source) {
        /* Destroy only the source we created. A concurrent external copy
           remains valid even if its cancellation hasn't arrived yet. */
        free_source(b->source); b->source = NULL;
    } else if (b->serial && expected < 0) {
        RuneMimeData *empty = rune_mime_create();
        int ok = rune_mime_add(empty, RUNE_PLAIN, NULL, 0)
            && rune_wayland_board_write(b, empty, 0) >= 0;
        rune_mime_free(empty);
        if (!ok) return 0;
        free_source(b->source); b->source = NULL;
    } else return 0;
    changed(b);
    wl_display_flush(b->display);
    return 1;
}
#endif

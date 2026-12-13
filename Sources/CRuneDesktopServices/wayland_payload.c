#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneLinuxWayland.h"
#include "wayland_payload.h"
#include <string.h>
#include <unistd.h>

/* One channel per data device. Typed values stay in the Swift session store.
   Native code owns the protocol proxies while Swift owns their lifetime policy.
   All calls are on the thread dispatching the SDL display's private queue. */
struct PayloadWindow {
    uint32_t id;
    uint64_t token;
    struct wl_surface *surface;
};

struct RuneWaylandPayloadChannel {
    struct wl_display *display;
    uint64_t display_generation;
    struct RuneWaylandDropStatus *target;
    struct RuneWaylandDragContext grab;
    struct wl_data_source *source;
    struct wl_data_offer *offer;
    GList *windows;
    char *mime;
    uint64_t drag, next_token;
    uint32_t seat, pending_window, private_serial;
    int left_pointer, dropped, accepting, dead, removed;
    RuneWaylandPayloadDispatch dispatch;
    void *owner;
};

static struct PayloadWindow *by_id(RuneWaylandPayloadChannel *c, uint32_t id) {
    for (GList *it = c->windows; it; it = it->next) {
        struct PayloadWindow *entry = it->data;
        if (entry->id == id) return entry;
    }
    return NULL;
}

static void send_event(RuneWaylandPayloadChannel *c, RuneWaylandPayloadEvent event) {
    if (!c || !c->dispatch) return;
    event.seat = c->seat;
    event.drag = c->drag;
    c->dispatch(c->owner, c, &event);
}

static uint32_t offer_id(RuneWaylandPayloadChannel *c) {
    return c && c->offer && rune_linux_wayland_display_matches(c->display, c->display_generation) ? wl_proxy_get_id((struct wl_proxy *)c->offer) : 0;
}

void rune_wayland_payload_destroy_offer(RuneWaylandPayloadChannel *c, uint32_t offer) {
    if (!offer || offer != offer_id(c)) return;
    if (c->dead) wl_proxy_destroy((struct wl_proxy *)c->offer);
    else wl_data_offer_destroy(c->offer);
    c->offer = NULL;
    c->accepting = 0;
}

void rune_wayland_payload_destroy_source(RuneWaylandPayloadChannel *c, uint64_t drag) {
    if (!c || !c->source || c->drag != drag) return;
    if (c->left_pointer) c->target->recover_left_press = 1;
    if (rune_linux_wayland_display_matches(c->display, c->display_generation)) {
        if (c->dead) wl_proxy_destroy((struct wl_proxy *)c->source);
        else wl_data_source_destroy(c->source);
    }
    c->source = NULL;
    c->drag = 0;
    c->dropped = 0;
    g_clear_pointer(&c->mime, g_free);
}

void rune_wayland_payload_check_display(RuneWaylandPayloadChannel *c) {
    if (!c || c->dead) return;
    if (rune_linux_wayland_display_matches(c->display, c->display_generation)) {
        if (!wl_display_get_error(c->display)) return;
    } else {
        c->offer = NULL;
        c->accepting = 0;
    }
    c->dead = 1;
    send_event(c, (RuneWaylandPayloadEvent){.kind = RunePayloadDisplayLost});
    rune_wayland_payload_destroy_offer(c, offer_id(c));
    rune_wayland_payload_destroy_source(c, c->drag);
}

void rune_wayland_payload_seat_removed(RuneWaylandPayloadChannel *c) {
    if (!c || c->dead || c->removed) return;
    c->removed = 1;
    send_event(c, (RuneWaylandPayloadEvent){.kind = RunePayloadSeatRemoved});
}

void rune_wayland_payload_close(RuneWaylandPayloadChannel *c) {
    if (!c) return;
    rune_wayland_payload_check_display(c);
    send_event(c, (RuneWaylandPayloadEvent){.kind = RunePayloadShutdown});
    rune_wayland_payload_destroy_offer(c, offer_id(c));
    rune_wayland_payload_destroy_source(c, c->drag);
    g_list_free_full(c->windows, g_free);
    g_free(c);
}

void rune_wayland_payload_cancel_local(RuneWaylandPayloadChannel *c, uint32_t serial) {
    if (!c || c->dead || c->dropped) return;
    if (c->source) send_event(c, (RuneWaylandPayloadEvent){.kind = RunePayloadCancelLocal});
    /* A native export can replace this private source during the same
       implicit grab. Only that exact grab can be handed off once. */
    if (c->private_serial == serial && c->target->consumed_serial == serial) {
        c->private_serial = 0;
        c->target->consumed_serial = 0;
    }
}

int rune_wayland_payload_window(uint32_t window, RuneWaylandPayloadWindow *out) {
    struct RuneWaylandDragContext grab;
    if (!window || !out || !rune_wayland_payload_context(window, &grab)) return 0;
    RuneWaylandPayloadChannel *c = grab.target->payload;
    if (!c) {
        c = grab.target->payload = g_new0(RuneWaylandPayloadChannel, 1);
        c->display = grab.display;
        c->display_generation = rune_linux_wayland_bind_display(grab.display);
        c->target = grab.target;
        c->seat = wl_proxy_get_id((struct wl_proxy *)grab.seat);
    }
    struct PayloadWindow *entry = by_id(c, window);
    if (!entry) {
        entry = g_new0(struct PayloadWindow, 1);
        entry->id = window;
        entry->token = ++c->next_token;
        c->windows = g_list_prepend(c->windows, entry);
    }
    entry->surface = grab.origin;
    c->grab = grab;
    c->pending_window = window;
    uint32_t version = wl_data_device_manager_get_version(grab.manager);
    *out = (RuneWaylandPayloadWindow){
        .channel = c, .owner = c->owner, .token = entry->token,
        .seat = c->seat, .serial = grab.serial, .version = version,
        .can_start = !c->dead && !c->removed && grab.serial && !grab.target->active &&
                     grab.target->consumed_serial != grab.serial
    };
    return 1;
}

void rune_wayland_payload_bind(RuneWaylandPayloadChannel *c, void *owner, RuneWaylandPayloadDispatch dispatch) {
    if (!c || c->dispatch) return;
    c->owner = owner;
    c->dispatch = dispatch;
}

void rune_wayland_payload_unregister(RuneWaylandPayloadChannel *c, uint32_t window, uint64_t token) {
    if (!c) return;
    struct PayloadWindow *entry = by_id(c, window);
    if (!entry || entry->token != token) return;
    c->windows = g_list_remove(c->windows, entry);
    g_free(entry);
    if (c->pending_window == window) c->pending_window = 0;
}

static void source_target(void *opaque, struct wl_data_source *source, const char *mime) {
    (void)opaque; (void)source; (void)mime;
}
static void source_send(void *opaque, struct wl_data_source *source, const char *mime, int32_t fd) {
    (void)opaque; (void)source; (void)mime;
    /* No receiver, even a matching MIME outside Rune, gets any payload bytes. */
    if (fd >= 0) close(fd);
}
static void source_action(void *opaque, struct wl_data_source *source, uint32_t action) {
    (void)opaque; (void)source; (void)action;
}
static void source_dropped(void *opaque, struct wl_data_source *source) {
    RuneWaylandPayloadChannel *c = opaque;
    if (c->source == source && c->left_pointer) c->target->recover_left_press = 1;
}
static void source_cancelled(void *opaque, struct wl_data_source *source) {
    RuneWaylandPayloadChannel *c = opaque;
    if (c->source == source) send_event(c, (RuneWaylandPayloadEvent){.kind = RunePayloadCancelled});
}
static void source_finished(void *opaque, struct wl_data_source *source) {
    RuneWaylandPayloadChannel *c = opaque;
    if (c->source == source) send_event(c, (RuneWaylandPayloadEvent){.kind = RunePayloadFinished});
}
static const struct wl_data_source_listener source_events = {
    .target = source_target, .send = source_send, .cancelled = source_cancelled,
    .dnd_drop_performed = source_dropped, .dnd_finished = source_finished, .action = source_action
};

int rune_wayland_payload_start(RuneWaylandPayloadChannel *c, uint32_t window, uint32_t serial,
                                uint64_t drag, const char *mime, uint32_t actions) {
    if (!c || c->dead || c->removed || c->source || !drag || !mime || !*mime ||
        !rune_linux_wayland_display_matches(c->display, c->display_generation) ||
        c->pending_window != window || !serial || serial != c->grab.serial ||
        c->target->active || c->target->consumed_serial == serial) return 0;
    c->source = wl_data_device_manager_create_data_source(c->grab.manager);
    if (!c->source) return 0;
    c->drag = drag;
    c->mime = g_strdup(mime);
    c->left_pointer = c->grab.left_pointer;
    if (c->left_pointer) c->target->last_left_press = SDL_AtomicGet(&c->target->left_presses);
    c->private_serial = c->target->consumed_serial = serial;
    wl_data_source_add_listener(c->source, &source_events, c);
    wl_data_source_offer(c->source, mime);
    if (wl_data_source_get_version(c->source) >= 3)
        wl_data_source_set_actions(c->source, actions & 3);
    wl_data_device_start_drag(c->grab.device, c->source, c->grab.origin, NULL, serial);
    return 1;
}

int rune_wayland_payload_enter(RuneWaylandPayloadChannel *c, struct wl_surface *surface, uint32_t serial,
                                struct wl_data_offer *offer, GPtrArray *mimes, uint32_t selected, float x, float y) {
    if (!c || c->dead || c->dropped || !c->source || !offer || !mimes ||
        !g_ptr_array_find_with_equal_func(mimes, c->mime, g_str_equal, NULL)) return 0;
    rune_wayland_payload_leave(c);
    c->offer = offer;
    RuneWaylandPayloadEvent event = {
        .kind = RunePayloadEnter, .serial = serial, .offer = offer_id(c),
        .version = wl_data_offer_get_version(offer), .selected = selected, .x = x, .y = y
    };
    for (GList *it = c->windows; it; it = it->next) {
        struct PayloadWindow *entry = it->data;
        if (entry->surface == surface) {
            event.window = entry->id;
            event.token = entry->token;
            break;
        }
    }
    send_event(c, event);
    return 1;
}

void rune_wayland_payload_motion(RuneWaylandPayloadChannel *c, float x, float y) {
    if (c && c->offer) send_event(c, (RuneWaylandPayloadEvent){.kind = RunePayloadMotion, .x = x, .y = y});
}
void rune_wayland_payload_action(RuneWaylandPayloadChannel *c, struct wl_data_offer *offer, uint32_t selected) {
    if (c && c->offer == offer)
        send_event(c, (RuneWaylandPayloadEvent){.kind = RunePayloadAction, .offer = offer_id(c), .selected = selected});
}
void rune_wayland_payload_leave(RuneWaylandPayloadChannel *c) {
    if (c && c->offer) send_event(c, (RuneWaylandPayloadEvent){.kind = RunePayloadLeave});
}
int rune_wayland_payload_drop(RuneWaylandPayloadChannel *c) {
    if (!c || !c->offer) return 0;
    c->dropped = c->accepting;
    send_event(c, (RuneWaylandPayloadEvent){.kind = RunePayloadDrop});
    return 1;
}

void rune_wayland_payload_accept(RuneWaylandPayloadChannel *c, uint32_t offer, uint32_t serial, const char *mime) {
    if (offer && offer_id(c) == offer && !c->dead) {
        c->accepting = mime != NULL;
        wl_data_offer_accept(c->offer, serial, mime);
    }
}
void rune_wayland_payload_actions(RuneWaylandPayloadChannel *c, uint32_t offer, uint32_t actions, uint32_t preferred) {
    if (offer && offer_id(c) == offer && !c->dead && wl_data_offer_get_version(c->offer) >= 3)
        wl_data_offer_set_actions(c->offer, actions, preferred);
}
void rune_wayland_payload_finish(RuneWaylandPayloadChannel *c, uint32_t offer) {
    if (offer && offer_id(c) == offer && !c->dead && wl_data_offer_get_version(c->offer) >= 3) {
        c->dropped = 1;
        wl_data_offer_finish(c->offer);
    }
}
void rune_wayland_payload_flush(RuneWaylandPayloadChannel *c) {
    if (c && !c->dead && rune_linux_wayland_display_matches(c->display, c->display_generation)) wl_display_flush(c->display);
}
#endif

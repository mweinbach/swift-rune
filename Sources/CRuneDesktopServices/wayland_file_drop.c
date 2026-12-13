#if defined(__linux__) && !defined(__ANDROID__)
#define _GNU_SOURCE
#include "RuneLinuxWayland.h"
#include "wayland_file_drop.h"
#include "services_internal.h"
#include "wayland_drag.h"
#include <SDL.h>
#include <SDL_syswm.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

#define MAX_PENDING_OFFERS 16u
#define MAX_PENDING_EVENTS 512u
#define MAX_DROP_BYTES (4u * 1024u * 1024u)

struct DropOffer {
    struct wl_display *display;
    uint64_t display_generation;
    uint32_t id;
    struct wl_data_offer *proxy;
};
struct ReadDrop {
    int fd;
    size_t limit;
    GByteArray *bytes;
    gint64 deadline;
    uint64_t attempt;
    uint32_t offer;
};
struct DropWindow {
    uint32_t id, marker, active;
    int bound;
    uint64_t token;
    struct wl_display *display;
    uint64_t display_generation;
    GQueue offers, events;
    struct ReadDrop *read;
};
static GList *windows;
static uint32_t event_type;
static uint64_t next_token;

static struct DropWindow *by_id(uint32_t id) {
    for (GList *it = windows; it; it = it->next) {
        struct DropWindow *w = it->data;
        if (w->id == id) return w;
    }
    return NULL;
}
static struct DropOffer *find_offer(struct DropWindow *w, uint32_t id) {
    if (!w) return NULL;
    for (GList *it = w->offers.head; it; it = it->next) {
        struct DropOffer *offer = it->data;
        if (offer->id == id && rune_linux_wayland_display_matches(offer->display, offer->display_generation)) return offer;
    }
    return NULL;
}
uint32_t rune_wayland_window_id(struct wl_surface *surface) {
    if (!surface) return 0;
    for (GList *it = windows; it; it = it->next) {
        struct DropWindow *w = it->data;
        SDL_Window *window = SDL_GetWindowFromID(w->id);
        SDL_SysWMinfo info;
        SDL_VERSION(&info.version);
        if (window && SDL_GetWindowWMInfo(window, &info) && info.subsystem == SDL_SYSWM_WAYLAND &&
            info.info.wl.surface == surface) return w->id;
    }
    return 0;
}
static void clear_read(struct DropWindow *w) {
    struct ReadDrop *r = w->read;
    if (!r) return;
    if (r->fd >= 0) close(r->fd);
    g_byte_array_unref(r->bytes);
    g_free(r);
    w->read = NULL;
}
static void dispose_event(gpointer value) {
    RuneWaylandDropEvent *event = value;
    rune_mime_free(event->payload);
    g_free(event);
}
static void dispose_offer(gpointer value) {
    struct DropOffer *offer = value;
    if (rune_linux_wayland_display_matches(offer->display, offer->display_generation)) wl_data_offer_destroy(offer->proxy);
    g_free(offer);
}
static void clear_window(struct DropWindow *w) {
    clear_read(w);
    g_queue_clear_full(&w->events, dispose_event);
    g_queue_clear_full(&w->offers, dispose_offer);
    w->active = 0;
}
static RuneWaylandDropEvent *push(struct DropWindow *w, uint32_t id, RuneWaylandDropKind kind) {
    RuneWaylandDropEvent *last = g_queue_peek_tail(&w->events);
    if (last && kind == RuneDropMotion && last->kind == kind && last->offer == id) return last;
    if (w->events.length >= MAX_PENDING_EVENTS) {
        clear_window(w);
        kind = RuneDropReset;
    }
    RuneWaylandDropEvent *event = g_new0(RuneWaylandDropEvent, 1);
    event->kind = kind;
    event->offer = id;
    event->token = w->token;
    g_queue_push_tail(&w->events, event);
    return event;
}
void rune_wayland_drop_register(uint32_t id) {
    if (by_id(id)) return;
    struct DropWindow *w = g_new0(struct DropWindow, 1);
    w->id = id;
    w->token = ++next_token;
    g_queue_init(&w->events);
    g_queue_init(&w->offers);
    windows = g_list_prepend(windows, w);
}

int rune_wayland_drop_bind(uint32_t id, int enabled) {
    struct DropWindow *w = by_id(id);
    if (!w) return 0;
    enabled = !!enabled;
    if (w->bound == enabled) return 1;
    if (enabled) {
        if (!event_type) event_type = SDL_RegisterEvents(1);
    } else {
        clear_window(w);
        if (rune_linux_wayland_display_matches(w->display, w->display_generation)) wl_display_flush(w->display);
        w->display = NULL;
    }
    w->bound = enabled;
    w->token = ++next_token;
    return 1;
}

void rune_wayland_drop_unregister(uint32_t id) {
    struct DropWindow *w = by_id(id);
    if (!w) return;
    windows = g_list_remove(windows, w);
    clear_window(w);
    g_free(w);
}
void rune_wayland_drop_disconnect(struct wl_display *display, uint64_t generation) {
    for (GList *it = windows; it; it = it->next) {
        struct DropWindow *w = it->data;
        if (w->display != display || w->display_generation != generation) continue;
        clear_window(w);
        w->display = NULL;
        push(w, 0, RuneDropDisconnected);
    }
}
uint32_t rune_wayland_drop_enter(struct wl_surface *surface, struct wl_data_offer *offer,
    struct wl_display *display, uint32_t serial, int allowed, GPtrArray *formats,
    int has_actions, uint32_t actions, uint32_t selected, float x, float y) {
    struct DropWindow *w = by_id(rune_wayland_window_id(surface));
    if (!w || !w->bound || !offer) return 0;
    if (w->offers.length >= MAX_PENDING_OFFERS || w->events.length >= MAX_PENDING_EVENTS - 1) {
        clear_window(w);
        push(w, 0, RuneDropReset);
    }
    uint64_t generation = rune_linux_wayland_bind_display(display);
    if (!generation) return 0;
    if (w->display && w->display_generation != generation) clear_window(w);
    w->display = display;
    w->display_generation = generation;
    struct DropOffer *entry = g_new(struct DropOffer, 1);
    entry->display = display;
    entry->display_generation = generation;
    entry->id = wl_proxy_get_id((struct wl_proxy *)offer);
    entry->proxy = offer;
    g_queue_push_tail(&w->offers, entry);
    w->active = entry->id;
    RuneWaylandDropEvent *event = push(w, entry->id, RuneDropEnter);
    event->x = x; event->y = y;
    event->serial = serial;
    event->version = wl_data_offer_get_version(offer);
    event->muted = !allowed;
    event->has_allowed = has_actions;
    event->allowed = actions;
    event->selected = selected;
    event->payload = rune_mime_create();
    for (guint i = 0; event->payload && i < formats->len; ++i)
        rune_mime_add(event->payload, g_ptr_array_index(formats, i), NULL, 0);
    return w->id;
}
void rune_wayland_drop_leave(uint32_t id) {
    struct DropWindow *w = by_id(id);
    if (w && w->active) {
        push(w, w->active, RuneDropLeave);
        w->active = 0;
    }
}
void rune_wayland_drop_motion(uint32_t id, float x, float y) {
    struct DropWindow *w = by_id(id);
    if (!w || !w->active) return;
    RuneWaylandDropEvent *event = push(w, w->active, RuneDropMotion);
    event->x = x; event->y = y;
}
void rune_wayland_drop_action(struct wl_data_offer *proxy, uint32_t action, int is_mask) {
    uint32_t id = wl_proxy_get_id((struct wl_proxy *)proxy);
    for (GList *it = windows; it; it = it->next) {
        struct DropWindow *w = it->data;
        struct DropOffer *entry = find_offer(w, id);
        if (!entry || entry->proxy != proxy) continue;
        RuneWaylandDropEvent *event = push(w, id, is_mask ? RuneDropAllowed : RuneDropSelected);
        if (is_mask) event->allowed = action;
        else event->selected = action;
        return;
    }
}
void rune_wayland_drop_receive(uint32_t id) {
    struct DropWindow *w = by_id(id);
    if (!w || !w->active) return;
    push(w, w->active, RuneDropRelease);
    /* All SDL events for this offer precede the private queue marker. It
       cannot mute a later SDL-only drop. */
    SDL_Event marker = {0};
    marker.type = event_type;
    marker.user.windowID = id;
    marker.user.code = (Sint32)++w->marker;
    if (event_type != (uint32_t)-1) SDL_PushEvent(&marker);
}
int rune_wayland_owns_drop(uint32_t id) {
    struct DropWindow *w = by_id(id);
    if (!w) return 0;
    struct RuneWaylandDragContext seat;
    if (!rune_wayland_drag_context(id, &seat)) return 0;
    if (w->active) return 1;
    if (!w->marker || event_type == (uint32_t)-1) return 0;
    int count = SDL_PeepEvents(NULL, 0, SDL_PEEKEVENT, event_type, event_type);
    if (count <= 0) return 0;
    SDL_Event *markers = g_new(SDL_Event, count);
    count = SDL_PeepEvents(markers, count, SDL_PEEKEVENT, event_type, event_type);
    int found = 0;
    for (int i = 0; i < count; ++i)
        if (markers[i].user.windowID == id && (uint32_t)markers[i].user.code == w->marker) found = 1;
    g_free(markers);
    return found;
}

void rune_wayland_drop_accept(uint32_t id, uint32_t offer, uint32_t serial, const char *mime) {
    struct DropOffer *entry = find_offer(by_id(id), offer);
    if (entry) wl_data_offer_accept(entry->proxy, serial, mime);
}
void rune_wayland_drop_actions(uint32_t id, uint32_t offer, uint32_t mask, uint32_t preferred) {
    struct DropOffer *entry = find_offer(by_id(id), offer);
    if (!entry || wl_data_offer_get_version(entry->proxy) < 3) return;
    mask &= 7;
    if ((preferred & (preferred - 1)) || !(preferred & mask)) preferred = 0;
    wl_data_offer_set_actions(entry->proxy, mask, preferred);
}
void rune_wayland_drop_read(uint32_t id, uint32_t offer, uint64_t attempt, const char *mime,
                            size_t max_bytes, uint32_t timeout_ms) {
    struct DropWindow *w = by_id(id);
    struct DropOffer *entry = find_offer(w, offer);
    if (!entry) return;
    clear_read(w);
    int fds[2];
    if (!mime || pipe2(fds, O_CLOEXEC)) {
        push(w, offer, RuneDropReadError)->attempt = attempt;
        return;
    }
    if (fcntl(fds[0], F_SETFL, O_NONBLOCK) < 0) {
        close(fds[0]); close(fds[1]);
        push(w, offer, RuneDropReadError)->attempt = attempt;
        return;
    }
    struct ReadDrop *r = w->read = g_new0(struct ReadDrop, 1);
    r->offer = offer;
    r->attempt = attempt;
    r->limit = MIN(max_bytes, MAX_DROP_BYTES);
    r->fd = fds[0];
    r->bytes = g_byte_array_new();
    r->deadline = g_get_monotonic_time() + (gint64)timeout_ms * 1000;
    wl_data_offer_receive(entry->proxy, mime, fds[1]);
    close(fds[1]);
}
void rune_wayland_drop_cancel_read(uint32_t id, uint64_t attempt) {
    struct DropWindow *w = by_id(id);
    if (w && w->read && w->read->attempt == attempt) clear_read(w);
}
void rune_wayland_drop_finish(uint32_t id, uint32_t offer) {
    struct DropOffer *entry = find_offer(by_id(id), offer);
    if (entry && wl_data_offer_get_version(entry->proxy) >= 3) wl_data_offer_finish(entry->proxy);
}
void rune_wayland_drop_destroy(uint32_t id, uint32_t offer) {
    struct DropWindow *w = by_id(id);
    struct DropOffer *entry = find_offer(w, offer);
    if (!entry) return;
    if (w->read && w->read->offer == offer) clear_read(w);
    g_queue_remove(&w->offers, entry);
    dispose_offer(entry);
}
void rune_wayland_drop_flush(uint32_t id) {
    struct DropWindow *w = by_id(id);
    if (w && rune_linux_wayland_display_matches(w->display, w->display_generation)) wl_display_flush(w->display);
}
int rune_wayland_drop_pending(uint32_t id) {
    struct DropWindow *w = by_id(id);
    return w && (w->read || !g_queue_is_empty(&w->events));
}
int rune_wayland_drop_poll(uint32_t id, RuneWaylandDropEvent *out) {
    struct DropWindow *w = by_id(id);
    if (!w || !out) return 0;
    RuneWaylandDropEvent *queued = g_queue_pop_head(&w->events);
    if (queued) {
        *out = *queued;
        g_free(queued);
        return 1;
    }
    struct ReadDrop *r = w->read;
    if (!r) return 0;
    *out = (RuneWaylandDropEvent){.kind = RuneDropReadTimeout, .offer = r->offer,
                                  .token = w->token, .attempt = r->attempt};
    uint8_t bytes[16384];
    while (g_get_monotonic_time() < r->deadline) {
        ssize_t n = read(r->fd, bytes, sizeof bytes);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return 0;
        if (n < 0) { out->kind = RuneDropReadError; break; }
        if (n == 0) {
            out->payload = rune_mime_create();
            if (out->payload && rune_mime_add(out->payload, "application/octet-stream", r->bytes->data, r->bytes->len))
                out->kind = RuneDropReadBytes;
            else out->kind = RuneDropReadError;
            break;
        }
        if ((size_t)n > r->limit - r->bytes->len) { out->kind = RuneDropReadTooLarge; break; }
        g_byte_array_append(r->bytes, bytes, (guint)n);
    }
    clear_read(w);
    return 1;
}
#endif

#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneLinuxWayland.h"
#include "WaylandPresentation.h"
#include "../CSDL2/shim.h"
#include <SDL2/SDL_syswm.h>
#include <errno.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <wayland-client.h>
#include "WaylandPresentationProtocol.inc"

enum { MaxPending = 64 };
struct Feedback {
    RuneLinuxPresentation *owner;
    struct wl_proxy *proxy;
    uint64_t sequence;
    bool frame;
};
struct RuneLinuxPresentation {
    struct wl_display *display;
    uint64_t display_generation;
    struct wl_surface *surface;
    struct wl_event_queue *queue;
    struct wl_registry *registry;
    struct wl_proxy *presentation;
    uint32_t global, clock;
    bool has_clock, dead;
    uint64_t next;
    struct Feedback requests[MaxPending];
    RuneLinuxPresented completed[MaxPending];
    size_t count, first;
};

bool rune_linux_presentation_translate(double now, int64_t clock_sec, int64_t clock_nsec,
                                      uint32_t hi, uint32_t lo, uint32_t nsec, double *out) {
    if (!out || !isfinite(now) || nsec >= 1000000000 || clock_nsec < 0 || clock_nsec >= 1000000000)
        return false;
    const uint64_t seconds = ((uint64_t)hi << 32) | lo;
    const __int128 diff = ((__int128)seconds - clock_sec) * 1000000000 + (int64_t)nsec - clock_nsec;
    if (diff > INT64_C(60000000000) || diff < -INT64_C(60000000000)) return false;
    *out = now + (double)diff / 1000000000.0;
    return isfinite(*out) && *out >= 0;
}

static void clear_feedback(struct Feedback *entry) {
    if (entry->proxy) wl_proxy_destroy(entry->proxy);
    entry->proxy = NULL;
}
static void complete(struct Feedback *entry, bool presented, bool has_clock, double at) {
    RuneLinuxPresentation *p = entry->owner;
    if (p->count == MaxPending) {
        p->first = (p->first + 1) % MaxPending;
        --p->count;
    }
    p->completed[(p->first + p->count++) % MaxPending] = (RuneLinuxPresented){
        .sequence = entry->sequence, .at = at, .presented = presented,
        .hasClock = has_clock, .frameCallback = entry->frame
    };
    clear_feedback(entry);
}

static void sync_output(void *data, struct wl_proxy *feedback, struct wl_output *output) {
    (void)data; (void)feedback; (void)output;
}
static void presented(void *data, struct wl_proxy *feedback, uint32_t hi, uint32_t lo,
                      uint32_t nsec, uint32_t refresh, uint32_t seq_hi, uint32_t seq_lo, uint32_t flags) {
    (void)feedback; (void)refresh; (void)seq_hi; (void)seq_lo; (void)flags;
    struct Feedback *entry = data;
    struct timespec clock_sample, now;
    double at = 0;
    const bool valid = entry->owner->has_clock
        && clock_gettime((clockid_t)entry->owner->clock, &clock_sample) == 0
        && clock_gettime(CLOCK_MONOTONIC, &now) == 0
        && rune_linux_presentation_translate((double)now.tv_sec + (double)now.tv_nsec * 1e-9,
            clock_sample.tv_sec, clock_sample.tv_nsec, hi, lo, nsec, &at);
    complete(entry, true, valid, at);
}
static void discarded(void *data, struct wl_proxy *feedback) {
    (void)feedback;
    complete(data, false, false, 0);
}
static void frame_done(void *data, struct wl_callback *cb, uint32_t time) {
    (void)cb; (void)time;
    complete(data, true, false, 0);
}
static void clock_id(void *data, struct wl_proxy *presentation, uint32_t id) {
    (void)presentation;
    RuneLinuxPresentation *p = data;
    p->clock = id;
    p->has_clock = true;
}
static const struct wl_callback_listener frame_listener = { .done = frame_done };
static void (*feedback_listener[])(void) = {
    (void (*)(void))sync_output, (void (*)(void))presented, (void (*)(void))discarded
};
static void (*clock_listener[])(void) = { (void (*)(void))clock_id };

static void global(void *data, struct wl_registry *registry, uint32_t name,
                   const char *interface, uint32_t version) {
    RuneLinuxPresentation *p = data;
    if (p->presentation || !version || strcmp(interface, rune_presentation_interface.name)) return;
    p->presentation = wl_registry_bind(registry, name, &rune_presentation_interface, version > 2 ? 2 : version);
    if (p->presentation) {
        p->global = name;
        wl_proxy_add_listener(p->presentation, clock_listener, p);
    }
}
static void removed(void *data, struct wl_registry *registry, uint32_t name) {
    (void)registry;
    RuneLinuxPresentation *p = data;
    if (p->global == name) p->has_clock = false;
}
static const struct wl_registry_listener globals = { .global = global, .global_remove = removed };

RuneLinuxPresentation *rune_presentation_for_surface(struct wl_display *display, struct wl_surface *surface) {
    if (!display || !surface) return NULL;
    RuneLinuxPresentation *p = calloc(1, sizeof *p);
    if (!p) return NULL;
    p->display = display;
    p->display_generation = rune_linux_wayland_bind_display(display);
    if (!p->display_generation) { free(p); return NULL; }
    p->surface = surface;
    p->queue = wl_display_create_queue(display);
    if (!p->queue) goto fail;
    struct wl_display *wrapper = wl_proxy_create_wrapper(display);
    if (!wrapper) goto fail;
    wl_proxy_set_queue((struct wl_proxy *)wrapper, p->queue);
    p->registry = wl_display_get_registry(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    if (!p->registry || wl_registry_add_listener(p->registry, &globals, p) != 0) goto fail;
    // Only dispatch the private queue. The window host owns the connection,
    // all of its other events and the surface's pending buffer state.
    if (wl_display_roundtrip_queue(display, p->queue) < 0) goto fail;
    if (p->presentation && wl_display_roundtrip_queue(display, p->queue) < 0) goto fail;
    return p;
fail:
    rune_linux_presentation_close(p);
    return NULL;
}

RuneLinuxPresentation *rune_linux_presentation_open(uint32_t window_id) {
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    SDL_Window *window = SDL_GetWindowFromID(window_id);
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (window && SDL_GetWindowWMInfo(window, &info) && info.subsystem == SDL_SYSWM_WAYLAND)
        return rune_presentation_for_surface(info.info.wl.display, info.info.wl.surface);
#endif
    return NULL;
}

void rune_linux_presentation_reset(RuneLinuxPresentation *p) {
    if (!p || !rune_linux_wayland_display_matches(p->display, p->display_generation)) return;
    for (size_t i = 0; i < MaxPending; ++i) clear_feedback(&p->requests[i]);
    p->count = p->first = 0;
}
void rune_linux_presentation_close(RuneLinuxPresentation *p) {
    if (!p) return;
    if (!rune_linux_wayland_display_matches(p->display, p->display_generation)) { free(p); return; }
    rune_linux_presentation_reset(p);
    if (p->presentation) {
        wl_proxy_marshal(p->presentation, 0);
        wl_proxy_destroy(p->presentation);
    }
    if (p->registry) wl_registry_destroy(p->registry);
    if (p->queue) wl_event_queue_destroy(p->queue);
    free(p);
}

static bool dispatch(RuneLinuxPresentation *p) {
    if (p->dead || !rune_linux_wayland_display_matches(p->display, p->display_generation)) return false;
    if (wl_display_dispatch_queue_pending(p->display, p->queue) < 0 || wl_display_get_error(p->display))
        p->dead = true;
    return !p->dead;
}

uint64_t rune_linux_presentation_request(RuneLinuxPresentation *p, bool allow_frame, bool *frame_callback) {
    if (!p || !frame_callback || !dispatch(p)) return 0;
    const bool frame = !p->presentation || !p->has_clock;
    if (frame && !allow_frame) return 0;
    if (++p->next == 0) ++p->next;
    struct Feedback *entry = &p->requests[(p->next - 1) % MaxPending];
    clear_feedback(entry);
    entry->owner = p;
    entry->sequence = p->next;
    entry->frame = frame;
    if (frame) {
        struct wl_surface *wrapper = wl_proxy_create_wrapper(p->surface);
        if (!wrapper) return 0;
        wl_proxy_set_queue((struct wl_proxy *)wrapper, p->queue);
        struct wl_callback *cb = wl_surface_frame(wrapper);
        wl_proxy_wrapper_destroy(wrapper);
        entry->proxy = (struct wl_proxy *)cb;
        if (cb && wl_callback_add_listener(cb, &frame_listener, entry)) clear_feedback(entry);
    } else {
        entry->proxy = wl_proxy_marshal_constructor_versioned(p->presentation, 1,
            &rune_presentation_feedback_interface, wl_proxy_get_version(p->presentation), p->surface, NULL);
        if (entry->proxy && wl_proxy_add_listener(entry->proxy, feedback_listener, entry)) clear_feedback(entry);
    }
    if (!entry->proxy) return 0;
    if (wl_display_flush(p->display) < 0 && errno != EAGAIN) {
        clear_feedback(entry);
        p->dead = true;
        return 0;
    }
    *frame_callback = frame;
    return entry->sequence;
}

bool rune_linux_presentation_pending(RuneLinuxPresentation *p) {
    if (!p || p->dead || !rune_linux_wayland_display_matches(p->display, p->display_generation)) return false;
    if (p->count) return true;
    for (size_t i = 0; i < MaxPending; ++i) if (p->requests[i].proxy) return true;
    return false;
}

int rune_linux_presentation_poll(RuneLinuxPresentation *p, RuneLinuxPresented *out) {
    if (!p || !out || !dispatch(p)) return -1;
    if (!p->count) return 0;
    *out = p->completed[p->first];
    p->first = (p->first + 1) % MaxPending;
    --p->count;
    return 1;
}
#endif

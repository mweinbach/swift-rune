#if defined(__linux__) && !defined(__ANDROID__)
#define _POSIX_C_SOURCE 200809L
#include "RuneLinuxWayland.h"
#include "RuneWaylandExport.h"
#include <SDL_syswm.h>
#include <errno.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <wayland-client.h>

int rune_linux_parent_ids(uint32_t id, uint32_t *xid, uintptr_t *display, uintptr_t *surface) {
    if (!xid || !display || !surface) return 0;
    *xid = *display = *surface = 0;
    SDL_Window *window = SDL_GetWindowFromID(id);
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (!window || !SDL_GetWindowWMInfo(window, &info)) return 0;
#ifdef SDL_VIDEO_DRIVER_X11
    if (info.subsystem == SDL_SYSWM_X11 && info.info.x11.window <= UINT32_MAX) {
        *xid = (uint32_t)info.info.x11.window;
        return *xid != 0;
    }
#endif
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    if (info.subsystem == SDL_SYSWM_WAYLAND && info.info.wl.display && info.info.wl.surface) {
        *display = (uintptr_t)info.info.wl.display;
        *surface = (uintptr_t)info.info.wl.surface;
        return 1;
    }
#endif
    return 0;
}

/* xdg-foreign-unstable-v2, exporter half. Keep these symbols private from SDL
   and from the transient importer on the same display. */
static const struct wl_message destroy = { "destroy", "", NULL };
static const struct wl_message handle_event = { "handle", "s", NULL };
static const struct wl_interface exported = { "zxdg_exported_v2", 1, 1, &destroy, 1, &handle_event };
static const struct wl_interface *export_args[] = { &exported, &wl_surface_interface };
static const struct wl_message requests[] = {
    { "destroy", "", NULL }, { "export_toplevel", "no", export_args }
};
static const struct wl_interface exporter = { "zxdg_exporter_v2", 1, 2, requests, 0, NULL };

struct ExportEntry {
    struct wl_proxy *object;
    uint32_t id;
    char *handle;
    struct ExportEntry *next;
};
struct RuneWaylandExport {
    struct wl_display *display;
    uint64_t display_generation;
    struct wl_event_queue *queue;
    struct wl_proxy *exporter;
    struct ExportEntry *entries;
};

static void global(void *data, struct wl_registry *registry, uint32_t name, const char *type, uint32_t version) {
    RuneWaylandExport *controller = data;
    if (!controller->exporter && version && !strcmp(type, exporter.name))
        controller->exporter = wl_registry_bind(registry, name, &exporter, 1);
}
static void removed(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data; (void)registry; (void)name;
}
static const struct wl_registry_listener registry_events = { global, removed };

static void synced(void *data, struct wl_callback *callback, uint32_t serial) {
    (void)callback; (void)serial;
    *(int *)data = 1;
}
static const struct wl_callback_listener sync_events = { synced };
static int64_t milliseconds(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

/* A stalled compositor cannot block a dialog indefinitely. Never dispatch SDL
   or unrelated app events inside this private startup handshake. */
static int wait_for_globals(RuneWaylandExport *c, int *done) {
    const int64_t deadline = milliseconds() + 500;
    for (;;) {
        if (wl_display_dispatch_queue_pending(c->display, c->queue) < 0) return 0;
        if (*done) return 1;
        int64_t left = deadline - milliseconds();
        if (left <= 0) return 0;
        if (wl_display_prepare_read_queue(c->display, c->queue) < 0) continue;
        struct pollfd fd = { wl_display_get_fd(c->display), POLLIN, 0 };
        if (wl_display_flush(c->display) < 0) {
            if (errno == EAGAIN) fd.events |= POLLOUT;
            else { wl_display_cancel_read(c->display); return 0; }
        }
        int ready = poll(&fd, 1, (int)left);
        int interrupted = ready < 0 && errno == EINTR;
        if (ready > 0 && (fd.revents & POLLIN)) {
            if (wl_display_read_events(c->display) < 0) return 0;
        } else {
            wl_display_cancel_read(c->display);
            if (!interrupted && (ready <= 0 || !(fd.revents & POLLOUT))) return 0;
        }
    }
}

static void handle(void *data, struct wl_proxy *proxy, const char *value) {
    struct ExportEntry *entry = data;
    if (entry->object != proxy || !value) return;
    free(entry->handle);
    entry->handle = strdup(value);
}
static const struct { void (*handle)(void *, struct wl_proxy *, const char *); } export_events = { handle };

static void release_entries(RuneWaylandExport *c, int send) {
    const bool alive = rune_linux_wayland_display_matches(c->display, c->display_generation);
    while (c->entries) {
        struct ExportEntry *entry = c->entries;
        c->entries = entry->next;
        if (alive) {
            if (send) wl_proxy_marshal(entry->object, 0);
            wl_proxy_destroy(entry->object);
        }
        free(entry->handle);
        free(entry);
    }
    if (alive && c->exporter) {
        if (send) wl_proxy_marshal(c->exporter, 0);
        wl_proxy_destroy(c->exporter);
    }
    c->exporter = NULL;
    if (alive && c->queue) wl_event_queue_destroy(c->queue);
    c->queue = NULL;
}

void rune_wayland_export_disarm(RuneWaylandExport *c) {
    /* Called before SDL disconnects. Release local proxies, never marshal.
       The controller can safely outlive both the display and its UI owner. */
    if (!c || !c->display) return;
    release_entries(c, 0);
    c->display = NULL;
}
int rune_wayland_export_dead(RuneWaylandExport *c) {
    if (!c || !c->display) return 1;
    if (rune_linux_wayland_display_matches(c->display, c->display_generation) && !wl_display_get_error(c->display)) return 0;
    rune_wayland_export_disarm(c);
    return 1;
}
static void flush(RuneWaylandExport *c) {
    if (wl_display_flush(c->display) < 0 && errno != EAGAIN) rune_wayland_export_disarm(c);
}
static int drain(RuneWaylandExport *c) {
    if (rune_wayland_export_dead(c)) return 0;
    if (wl_display_dispatch_queue_pending(c->display, c->queue) >= 0) return 1;
    rune_wayland_export_disarm(c);
    return 0;
}

RuneWaylandExport *rune_wayland_export_open(uintptr_t display) {
    if (!display) return NULL;
    RuneWaylandExport *c = calloc(1, sizeof(*c));
    if (!c) return NULL;
    c->display = (struct wl_display *)display;
    c->display_generation = rune_linux_wayland_bind_display(c->display);
    if (rune_wayland_export_dead(c)) { free(c); return NULL; }
    c->queue = wl_display_create_queue(c->display);
    struct wl_display *wrapper = c->queue ? wl_proxy_create_wrapper(c->display) : NULL;
    if (!wrapper) { rune_wayland_export_close(c); return NULL; }
    wl_proxy_set_queue((struct wl_proxy *)wrapper, c->queue);
    struct wl_registry *registry = wl_display_get_registry(wrapper);
    struct wl_callback *sync = wl_display_sync(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    int done = 0;
    int ok = registry && sync && wl_registry_add_listener(registry, &registry_events, c) == 0 &&
        wl_callback_add_listener(sync, &sync_events, &done) == 0 && wait_for_globals(c, &done);
    if (sync) wl_callback_destroy(sync);
    if (registry) wl_registry_destroy(registry);
    if (!ok || !c->exporter) { rune_wayland_export_close(c); return NULL; }
    return c;
}
uint32_t rune_wayland_export_toplevel(RuneWaylandExport *c, uintptr_t surface) {
    if (!surface || rune_wayland_export_dead(c)) return 0;
    struct ExportEntry *entry = calloc(1, sizeof(*entry));
    if (!entry) return 0;
    entry->object = wl_proxy_marshal_constructor(c->exporter, 1, &exported, NULL, (struct wl_surface *)surface);
    if (!entry->object) { free(entry); return 0; }
    if (wl_proxy_add_listener(entry->object, (void (**)(void))&export_events, entry) != 0) {
        wl_proxy_marshal(entry->object, 0);
        wl_proxy_destroy(entry->object);
        free(entry);
        return 0;
    }
    uint32_t id = entry->id = wl_proxy_get_id(entry->object);
    entry->next = c->entries;
    c->entries = entry;
    flush(c);
    return c->display ? id : 0;
}
char *rune_wayland_export_take_handle(RuneWaylandExport *c, uint32_t id) {
    if (!id || !drain(c)) return NULL;
    for (struct ExportEntry *entry = c->entries; entry; entry = entry->next) {
        if (entry->id != id) continue;
        char *value = entry->handle;
        entry->handle = NULL;
        return value;
    }
    return NULL;
}
void rune_wayland_export_destroy(RuneWaylandExport *c, uint32_t id, int send) {
    if (!id || rune_wayland_export_dead(c)) return;
    for (struct ExportEntry **link = &c->entries; *link; link = &(*link)->next) {
        struct ExportEntry *entry = *link;
        if (entry->id != id) continue;
        *link = entry->next;
        wl_proxy_marshal(entry->object, 0);
        wl_proxy_destroy(entry->object);
        free(entry->handle);
        free(entry);
        if (drain(c) && send) flush(c);
        return;
    }
}
void rune_wayland_export_close(RuneWaylandExport *c) {
    if (!c) return;
    if (!rune_wayland_export_dead(c)) {
        release_entries(c, 1);
        flush(c);
    }
    free(c);
}
#endif

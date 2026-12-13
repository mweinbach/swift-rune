#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneSessionLock.h"
#include <wayland-client.h>
#include <errno.h>
#include <poll.h>
#include <string.h>

/* wayland-scanner private-code output for ext-session-lock-v1, namespaced so
 * another client of the protocol can be linked into a Rune application. */
#include "ext_session_lock_v1.inc"

struct RuneSessionLock {
    struct wl_display *display; /* borrowed from GDK */
    struct wl_event_queue *queue;
    struct wl_registry *registry;
    uint32_t name;
    struct wl_proxy *manager, *lock;
    struct wl_callback *sync;
    uint64_t lock_id, sync_id;
    /* At most locked, finished and a sync acknowledgment before Swift polls.
     * No second request can be sent while a previous lock is still active. */
    RuneSessionEvent events[3];
    size_t count;
    int failed;
};
struct RuneSessionSurface {
    struct wl_proxy *role;
    RuneSessionConfigure configure;
    int pending;
};

static void global(void *data, struct wl_registry *registry, uint32_t name,
                   const char *interface, uint32_t version) {
    RuneSessionLock *s = data;
    if (version >= 1 && !s->manager && !strcmp(interface, rune_ext_session_lock_manager_v1_interface.name)) {
        s->manager = wl_registry_bind(registry, name, &rune_ext_session_lock_manager_v1_interface, 1);
        if (s->manager) s->name = name;
    }
}

static void removed(void *data, struct wl_registry *registry, uint32_t name) {
    (void)registry;
    RuneSessionLock *s = data;
    if (s->manager && name == s->name) {
        wl_proxy_marshal(s->manager, 0); /* destroy */
        wl_proxy_destroy(s->manager);
        s->manager = NULL;
    }
}

RuneSessionLock *rune_session_lock_open(void *display) {
    if (!display) return NULL;
    RuneSessionLock *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    s->display = display;
    s->queue = wl_display_create_queue(s->display);
    if (s->queue) {
        struct wl_display *wrapper = wl_proxy_create_wrapper(s->display);
        if (wrapper) {
            wl_proxy_set_queue((struct wl_proxy *)wrapper, s->queue);
            s->registry = wl_display_get_registry(wrapper);
            wl_proxy_wrapper_destroy(wrapper);
        }
    }
    static const struct wl_registry_listener listener = { global, removed };
    if (!s->registry || wl_registry_add_listener(s->registry, &listener, s) < 0 ||
        wl_display_roundtrip_queue(s->display, s->queue) < 0) {
        rune_session_lock_close(s);
        return NULL;
    }
    return s;
}

int rune_session_lock_failed(RuneSessionLock *s) {
    return !s || s->failed || wl_display_get_error(s->display);
}
int rune_session_lock_supported(RuneSessionLock *s) {
    return !rune_session_lock_failed(s) && s->manager;
}

static void enqueue(RuneSessionLock *s, uint64_t id, RuneSessionEventKind kind) {
    if (s->count >= sizeof(s->events) / sizeof(*s->events)) { s->failed = 1; return; }
    s->events[s->count++] = (RuneSessionEvent){ id, kind };
}
static void locked(void *data, struct wl_proxy *lock) {
    RuneSessionLock *s = data;
    if (s->lock == lock) enqueue(s, s->lock_id, RuneSessionLocked);
}
static void finished(void *data, struct wl_proxy *lock) {
    RuneSessionLock *s = data;
    if (s->lock == lock) enqueue(s, s->lock_id, RuneSessionFinished);
}
static void synced(void *data, struct wl_callback *sync, uint32_t serial) {
    (void)serial;
    RuneSessionLock *s = data;
    if (s->sync == sync) {
        s->sync = NULL;
        enqueue(s, s->sync_id, RuneSessionUnlocked);
    }
    wl_callback_destroy(sync);
}

void rune_session_lock_request(RuneSessionLock *s, uint64_t id) {
    if (!rune_session_lock_supported(s) || s->lock) return;
    s->lock_id = id;
    s->lock = wl_proxy_marshal_constructor(s->manager, 1, &rune_ext_session_lock_v1_interface, NULL);
    static void (*listener[])(void) = { (void (*)(void))locked, (void (*)(void))finished };
    if (!s->lock || wl_proxy_add_listener(s->lock, listener, s) < 0) s->failed = 1;
}
void rune_session_lock_destroy(RuneSessionLock *s, uint64_t id, int held) {
    if (!s || !s->lock || s->lock_id != id) return;
    /* Once locked, only the explicit unlock_and_destroy is legal. */
    wl_proxy_marshal(s->lock, held ? 2 : 0);
    wl_proxy_destroy(s->lock);
    s->lock = NULL;
}
void rune_session_lock_sync(RuneSessionLock *s, uint64_t id) {
    if (!s || s->sync) return;
    struct wl_display *wrapper = wl_proxy_create_wrapper(s->display);
    if (!wrapper) { s->failed = 1; return; }
    wl_proxy_set_queue((struct wl_proxy *)wrapper, s->queue);
    s->sync_id = id;
    s->sync = wl_display_sync(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    static const struct wl_callback_listener listener = { synced };
    if (!s->sync || wl_callback_add_listener(s->sync, &listener, s) < 0) s->failed = 1;
}
void rune_session_lock_cancel_sync(RuneSessionLock *s, uint64_t id) {
    if (!s || !s->sync || s->sync_id != id) return;
    wl_callback_destroy(s->sync);
    s->sync = NULL;
}
int rune_session_lock_pending(RuneSessionLock *s) {
    return s && s->count != 0;
}
int rune_session_lock_dispatch(RuneSessionLock *s) {
    if (!s) return 0;
    if (wl_display_dispatch_queue_pending(s->display, s->queue) < 0) s->failed = 1;
    return !rune_session_lock_failed(s);
}
int rune_session_lock_next(RuneSessionLock *s, RuneSessionEvent *out) {
    if (!s || !s->count || !out) return 0;
    *out = s->events[0];
    --s->count;
    memmove(s->events, s->events + 1, sizeof(*s->events) * s->count);
    return 1;
}
int rune_session_lock_flush(RuneSessionLock *s) {
    if (rune_session_lock_failed(s)) return -1;
    if (wl_display_flush(s->display) >= 0) return 0;
    return errno == EAGAIN ? 1 : -1;
}
RuneLockReadResult rune_session_lock_read(RuneSessionLock *s, int milliseconds, int write) {
    /* Used only during explicit unlock on process exit, after normal GDK
     * dispatch stops. Every prepare is paired with either a read or cancel. */
    if (rune_session_lock_failed(s) || milliseconds < 0) return RuneLockError;
    if (wl_display_prepare_read_queue(s->display, s->queue) < 0)
        return errno == EAGAIN ? RuneLockRetry : RuneLockError;
    struct pollfd p = { .fd = wl_display_get_fd(s->display), .events = POLLIN | (write ? POLLOUT : 0) };
    int rc = poll(&p, 1, milliseconds);
    if (rc > 0 && (p.revents & POLLIN))
        return wl_display_read_events(s->display) == 0 ? RuneLockRead : RuneLockError;
    int error = errno;
    wl_display_cancel_read(s->display);
    if (rc == 0) return RuneLockTimeout;
    if ((rc < 0 && error != EINTR) || (p.revents & (POLLHUP | POLLERR | POLLNVAL))) return RuneLockError;
    return RuneLockRetry;
}

/* The display owner has already disconnected. Its proxies and queue cannot
 * be accessed, not even for local callback destruction. */
void rune_session_lock_forget(RuneSessionLock *s) { free(s); }

void rune_session_lock_close(RuneSessionLock *s) {
    if (!s) return;
    rune_session_lock_cancel_sync(s, s->sync_id);
    /* Never unlock on drop. Withdrawing from an active session without an
     * explicit unlock leaves the compositor in its protected state. */
    if (s->lock) wl_proxy_destroy(s->lock);
    int failed = rune_session_lock_failed(s);
    if (s->manager) {
        if (failed) wl_proxy_destroy(s->manager);
        else removed(s, s->registry, s->name);
    }
    if (s->registry) wl_registry_destroy(s->registry);
    if (s->queue) wl_event_queue_destroy(s->queue);
    if (!failed) wl_display_flush(s->display);
    free(s);
}

uint32_t rune_session_output_id(void *output) {
    return output ? wl_proxy_get_id(output) : 0;
}
static void configure(void *data, struct wl_proxy *role, uint32_t serial, uint32_t width, uint32_t height) {
    RuneSessionSurface *s = data;
    if (role != s->role) return;
    /* Coalesce to the latest size before the next buffer commit. */
    s->configure = (RuneSessionConfigure){ serial, width, height };
    s->pending = 1;
}
RuneSessionSurface *rune_session_surface_new(RuneSessionLock *s, uint64_t id, void *surface, void *output) {
    if (!s || !surface || !output || !s->lock || s->lock_id != id) return NULL;
    RuneSessionSurface *r = calloc(1, sizeof(*r));
    if (!r) return NULL;
    r->role = wl_proxy_marshal_constructor(s->lock, 1, &rune_ext_session_lock_surface_v1_interface,
                                           NULL, surface, output);
    static void (*listener[])(void) = { (void (*)(void))configure };
    if (!r->role || wl_proxy_add_listener(r->role, listener, r) < 0) {
        rune_session_surface_destroy(r, 0);
        return NULL;
    }
    return r;
}
int rune_session_surface_configure(RuneSessionSurface *s, RuneSessionConfigure *out) {
    if (!s || !out || !s->pending) return 0;
    *out = s->configure;
    return 1;
}
int rune_session_surface_ack(RuneSessionSurface *s, uint32_t serial) {
    if (!s || !s->pending || s->configure.serial != serial) return 0;
    wl_proxy_marshal(s->role, 1, serial);
    s->pending = 0;
    return 1;
}
void rune_session_surface_destroy(RuneSessionSurface *s, int local_only) {
    if (!s) return;
    if (s->role) {
        if (!local_only) wl_proxy_marshal(s->role, 0);
        wl_proxy_destroy(s->role);
    }
    free(s);
}
#endif

#pragma once
#include <errno.h>
#include <poll.h>
#include <stdbool.h>
#include <time.h>
#include <wayland-client.h>

// Shared by transient-parent admission and display teardown. Dispatch
// only the supplied private queue, leaving SDL's input and window events
// queued. One absolute deadline covers flush back-pressure and interrupted
// waits as well as the compositor's reply.
enum RuneWaylandSyncResult { RuneSyncDone, RuneSyncTimedOut, RuneSyncFailed, RuneSyncNotWayland };
enum { RuneWaylandSyncTimeoutMs = 250 };

static inline void rune_sync_done(void *data, struct wl_callback *callback, uint32_t serial) {
    (void)callback;
    (void)serial;
    *(bool *)data = true;
}

static inline double rune_sync_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

static inline enum RuneWaylandSyncResult rune_wayland_sync_queue(
        struct wl_display *display, struct wl_event_queue *queue, double deadline) {
    if (!display) return RuneSyncNotWayland;
    if (!queue || wl_display_get_error(display)) return RuneSyncFailed;
    struct wl_display *wrapper = wl_proxy_create_wrapper(display);
    if (!wrapper) return RuneSyncFailed;
    wl_proxy_set_queue((struct wl_proxy *)wrapper, queue);
    struct wl_callback *callback = wl_display_sync(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    if (!callback) return RuneSyncFailed;
    bool done = false;
    static const struct wl_callback_listener listener = {rune_sync_done};
    if (wl_callback_add_listener(callback, &listener, &done)) {
        wl_callback_destroy(callback);
        return RuneSyncFailed;
    }
    enum RuneWaylandSyncResult result = RuneSyncTimedOut;
    for (;;) {
        if (wl_display_dispatch_queue_pending(display, queue) < 0) { result = RuneSyncFailed; break; }
        if (done) { result = RuneSyncDone; break; }
        int wait = (int)(deadline - rune_sync_now_ms());
        if (wait <= 0) break;
        if (wl_display_prepare_read_queue(display, queue) != 0) continue;
        struct pollfd fd = {.fd = wl_display_get_fd(display), .events = POLLIN};
        if (wl_display_flush(display) < 0) {
            if (errno != EAGAIN) {
                wl_display_cancel_read(display);
                result = RuneSyncFailed;
                break;
            }
            fd.events |= POLLOUT;
        }
        int ready = poll(&fd, 1, wait);
        if (ready <= 0 || !(fd.revents & POLLIN)) {
            int error = errno;
            wl_display_cancel_read(display);
            if (ready < 0 && error == EINTR) continue;
            if (!ready) break;
            if (ready < 0 || (fd.revents & (POLLERR | POLLHUP | POLLNVAL))) { result = RuneSyncFailed; break; }
            continue;
        }
        if (wl_display_read_events(display) < 0 && errno != EAGAIN) { result = RuneSyncFailed; break; }
    }
    // Destroy the callback even after a timeout. A late reply must not
    // retain a pointer into this stack frame or target a freed queue.
    wl_callback_destroy(callback);
    return result;
}

static inline enum RuneWaylandSyncResult rune_wayland_sync_display(
        struct wl_display *display, int timeout_ms) {
    if (!display) return RuneSyncNotWayland;
    if (wl_display_get_error(display)) return RuneSyncFailed;
    double deadline = rune_sync_now_ms() + timeout_ms;
    struct wl_event_queue *queue = wl_display_create_queue(display);
    if (!queue) return RuneSyncFailed;
    enum RuneWaylandSyncResult result = rune_wayland_sync_queue(display, queue, deadline);
    wl_event_queue_destroy(queue);
    return result;
}

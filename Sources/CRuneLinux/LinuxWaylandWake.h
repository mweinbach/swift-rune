// SPDX-License-Identifier: MIT
#ifndef RUNE_LINUX_WAYLAND_WAKE_H
#define RUNE_LINUX_WAYLAND_WAKE_H
#ifdef SDL_VIDEO_DRIVER_WAYLAND
#include <errno.h>
#include <poll.h>
#include <sys/eventfd.h>
#include <unistd.h>

// SDL_WaitEvent can pump an entire foreign Wayland queue and then go
// straight back to sleep because it produced no SDL events. When the app
// registered a queue, wait on readiness instead. SDL owns *all* socket
// reads and default-queue dispatch. Producers interrupt this wait with a
// counter so concurrent wakes cannot fill a pipe or lose an edge.
static int display_wake_fd = -1;
static pthread_mutex_t display_wake_lock = PTHREAD_MUTEX_INITIALIZER;

static void notify_display_wait(int fd) {
    if (fd < 0) return;
    while (eventfd_write(fd, 1) < 0 && errno == EINTR) {}
}

static int SDLCALL watch_pushed_event(void *context, SDL_Event *event) {
    // SDL invokes this before inserting an event. Rune producers also
    // signal after insertion so a simultaneous drain never strands them.
    if (!wayland_video_thread && event->type != SDL_POLLSENTINEL)
        notify_display_wait((int)(intptr_t)context);
    return 1;
}

static void display_event_pushed(void) {
    if (wayland_video_thread) return;
    pthread_mutex_lock(&display_wake_lock);
    notify_display_wait(display_wake_fd);
    pthread_mutex_unlock(&display_wake_lock);
}

bool rune_linux_display_wake_on_read(bool enabled) {
    if (enabled == (display_wake_fd >= 0)) return true;
    if (enabled) {
        int fd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
        if (fd < 0) return false;
        SDL_AddEventWatch(watch_pushed_event, (void *)(intptr_t)fd);
        pthread_mutex_lock(&display_wake_lock);
        display_wake_fd = fd;
        pthread_mutex_unlock(&display_wake_lock);
    } else {
        SDL_DelEventWatch(watch_pushed_event, (void *)(intptr_t)display_wake_fd);
        pthread_mutex_lock(&display_wake_lock);
        close(display_wake_fd);
        display_wake_fd = -1;
        pthread_mutex_unlock(&display_wake_lock);
    }
    return true;
}

// Returns 0 for a private queue read as well as an ordinary timeout.
// Never pump between the application's pending probe and the poll. An
// eager pump there could consume the only socket edge we were waiting for.
static int wait_display_event(struct wl_display *display, int timeout, SDL_Event *event) {
    if (wl_display_get_error(display)) return -1;
    eventfd_t count;
    while (eventfd_read(display_wake_fd, &count) < 0 && errno == EINTR) {}
    int queued = SDL_PeepEvents(event, 1, SDL_GETEVENT, SDL_FIRSTEVENT, SDL_LASTEVENT);
    if (queued != 0) return queued;
    struct pollfd watch[2] = {
        { .fd = wl_display_get_fd(display), .events = POLLIN },
        { .fd = display_wake_fd, .events = POLLIN }
    };
    if (wl_display_flush(display) < 0) {
        if (errno != EAGAIN) return -1;
        watch[0].events |= POLLOUT;
    }
    // SDL synthesizes Wayland key repeat from a pump, without a new fd
    // edge. Keep its normal polling cadence only while a key is down.
    int keys = 0;
    const Uint8 *pressed = SDL_GetKeyboardState(&keys);
    if (timeout < 0 || timeout > 10) {
        for (int i = 0; i < keys; ++i) {
            if (pressed[i]) { timeout = 10; break; }
        }
    }
    if (poll(watch, 2, timeout) < 0 && errno != EINTR) return -1;
    SDL_PumpEvents();
    queued = SDL_PeepEvents(event, 1, SDL_GETEVENT, SDL_FIRSTEVENT, SDL_LASTEVENT);
    if (!queued && (wl_display_get_error(display) ||
                    (watch[0].revents & (POLLERR | POLLHUP | POLLNVAL)))) return -1;
    return queued;
}
#else
static void display_event_pushed(void) {}
bool rune_linux_display_wake_on_read(bool enabled) { return !enabled; }
#endif
#endif

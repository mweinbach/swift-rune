// Exercise the actual libwayland-client queue against a private wire peer.
// The peer recognizes wl_display.sync and returns wl_callback.done.
#define _POSIX_C_SOURCE 200809L
#include <assert.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <sys/socket.h>
#include <unistd.h>
#include "WaylandSync.h"
#include "RuneLinuxWayland.h"

static struct wl_display *connect_pair(int *peer) {
    int sockets[2];
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) == 0);
    struct wl_display *display = wl_display_connect_to_fd(sockets[0]);
    assert(display);
    *peer = sockets[1];
    return display;
}

static uint32_t receive_callback(int peer) {
    uint32_t wire[3];
    assert(recv(peer, wire, sizeof wire, MSG_WAITALL) == (ssize_t)sizeof wire);
    assert(wire[0] == 1 && wire[1] == (12u << 16) && wire[2] > 1);
    return wire[2];
}

static void reply(int peer, uint32_t callback) {
    uint32_t wire[] = {
        callback, (12u << 16), 42,       // wl_callback.done
        1, (12u << 16) | 1, callback    // wl_display.delete_id
    };
    assert(write(peer, wire, sizeof wire) == (ssize_t)sizeof wire);
}

struct Pending { int peer; int count; };
static void *answer(void *context) {
    struct Pending *pending = context;
    for (int i = 0; i < pending->count; ++i) {
        reply(pending->peer, receive_callback(pending->peer));
    }
    return NULL;
}

static void answered(void) {
    int peer;
    struct wl_display *display = connect_pair(&peer);
    // A default-queue callback sent before the shutdown request belongs
    // to SDL. The private teardown dispatch must never reenter SDL here.
    bool dispatched = false;
    struct wl_callback *existing = wl_display_sync(display);
    static const struct wl_callback_listener listener = {rune_sync_done};
    assert(wl_callback_add_listener(existing, &listener, &dispatched) == 0);
    struct Pending pending = {peer, 2};
    pthread_t thread;
    assert(pthread_create(&thread, NULL, answer, &pending) == 0);
    assert(rune_wayland_sync_display(display, 500) == RuneSyncDone);
    assert(pthread_join(thread, NULL) == 0);
    assert(!dispatched);
    assert(wl_display_dispatch_pending(display) >= 0 && dispatched);
    wl_callback_destroy(existing);
    close(peer);
    wl_display_disconnect(display);
}

static void disconnected(void) {
    int peer;
    struct wl_display *display = connect_pair(&peer);
    close(peer);
    double start = rune_sync_now_ms();
    assert(rune_wayland_sync_display(display, 2000) == RuneSyncFailed);
    assert(rune_sync_now_ms() - start < 500);
    assert(rune_wayland_sync_display(display, 2000) == RuneSyncFailed);
    wl_display_disconnect(display);
}

static void silent_then_late(void) {
    int peer;
    struct wl_display *display = connect_pair(&peer);
    double start = rune_sync_now_ms();
    assert(rune_wayland_sync_display(display, 40) == RuneSyncTimedOut);
    double elapsed = rune_sync_now_ms() - start;
    assert(elapsed >= 30 && elapsed < 500);
    // Destroying the private queue must leave the display usable when a
    // delayed answer arrives for the callback whose wait expired.
    reply(peer, receive_callback(peer));
    struct Pending pending = {peer, 1};
    pthread_t thread;
    assert(pthread_create(&thread, NULL, answer, &pending) == 0);
    assert(rune_wayland_sync_display(display, 500) == RuneSyncDone);
    assert(pthread_join(thread, NULL) == 0);
    assert(!wl_display_get_error(display));
    close(peer);
    wl_display_disconnect(display);
}

static void display_generations(void) {
    assert(!rune_linux_wayland_mark_display_live(NULL));
    assert(!rune_linux_wayland_bind_display(NULL));
    assert(!rune_linux_wayland_display_matches(NULL, 0));
    rune_linux_wayland_mark_display_dead(NULL);
    int a, b;
    struct wl_display *first = connect_pair(&a);
    struct wl_display *second = connect_pair(&b);
    uint64_t old = rune_linux_wayland_mark_display_live(first);
    uint64_t other = rune_linux_wayland_bind_display(second);
    assert(old && other && old != other);
    assert(old == rune_linux_wayland_bind_display(first));
    assert(rune_linux_wayland_display_matches(first, old));
    assert(!rune_linux_wayland_display_matches(first, other));
    rune_linux_wayland_mark_display_dead(first);
    rune_linux_wayland_mark_display_dead(first);
    assert(!rune_linux_wayland_display_alive(first));
    assert(rune_linux_wayland_display_matches(second, other));
    // Model a new owner receiving the same address from the allocator.
    uint64_t fresh = rune_linux_wayland_mark_display_live(first);
    assert(fresh && old != fresh);
    assert(!rune_linux_wayland_display_matches(first, old));
    assert(rune_linux_wayland_display_matches(first, fresh));
    rune_linux_wayland_mark_display_dead(first);
    rune_linux_wayland_mark_display_dead(second);
    wl_display_disconnect(first);
    wl_display_disconnect(second);
    close(a);
    close(b);
}

int main(void) {
    display_generations();
    signal(SIGPIPE, SIG_IGN);
    assert(RuneWaylandSyncTimeoutMs == 250);
    assert(rune_wayland_sync_display(NULL, 250) == RuneSyncNotWayland);
    answered();
    disconnected();
    silent_then_late();
    puts("Wayland teardown passed");
    return 0;
}

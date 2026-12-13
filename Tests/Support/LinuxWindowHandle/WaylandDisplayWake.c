// SPDX-License-Identifier: MIT
// A callback on an application-private queue is deliberately invisible to
// SDL. A shared-display read must still return control to the UI thread.
#include "CRuneLinux.h"
#include <SDL2/SDL.h>
#include <SDL2/SDL_syswm.h>
#include <wayland-client.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "line %d: %s (%s)\n", __LINE__, #expr, SDL_GetError()); \
    exit(EXIT_FAILURE); \
} } while (0)

static void delivered(void *state, struct wl_callback *callback, uint32_t serial) {
    (void)serial;
    *(bool *)state = true;
    wl_callback_destroy(callback);
}

static void *notify(void *data) {
    SDL_Delay(15);
    rune_linux_wake(0, *(uint32_t *)data);
    return NULL;
}

static int next(int timeout) {
    RuneLinuxEvent event;
    int result = rune_linux_next_event(timeout, &event);
    CHECK(result >= 0);
    rune_linux_free(event.text);
    return result && event.kind == RuneLinuxWake;
}

static void exercise(void) {
    uint32_t wake = rune_linux_group_begin();
    CHECK(wake);
    RuneLinuxWindowOptions opts = {.width = 120, .height = 80, .visible = false, .borderless = true};
    RuneLinuxWindow *host = rune_linux_open_cpu("Foreign queue", opts);
    CHECK(host);
    SDL_SysWMinfo info = {0};
    SDL_VERSION(&info.version);
    CHECK(SDL_GetWindowWMInfo(SDL_GetWindowFromID(rune_linux_id(host)), &info));
    CHECK(info.subsystem == SDL_SYSWM_WAYLAND);
    struct wl_display *display = info.info.wl.display;
    struct wl_event_queue *queue = wl_display_create_queue(display);
    CHECK(queue);
    CHECK(rune_linux_display_wake_on_read(true));
    CHECK(rune_linux_display_wake_on_read(true));
    for (unsigned round = 0; round < 6; ++round) {
        Uint32 start = SDL_GetTicks();
        bool done = false;
        struct wl_callback *callback = wl_display_sync(display);
        static const struct wl_callback_listener listener = { delivered };
        CHECK(callback);
        wl_proxy_set_queue((struct wl_proxy *)callback, queue);
        CHECK(wl_callback_add_listener(callback, &listener, &done) == 0);
        while (!done) {
            // No app thread is driving a read or a round trip.
            CHECK(!next(1500));
            CHECK(SDL_GetTicks() - start < 1200);
            CHECK(wl_display_dispatch_queue_pending(display, queue) >= 0);
        }
        pthread_t producer;
        CHECK(!pthread_create(&producer, NULL, notify, &wake));
        while (!next(1500)) CHECK(SDL_GetTicks() - start < 1200);
        CHECK(!pthread_join(producer, NULL));
        CHECK(SDL_GetTicks() - start < 1200);
    }
    // Once the observer quiesces, its fd must not keep the loop awake.
    Uint32 start = SDL_GetTicks();
    int turns = 0;
    while (SDL_GetTicks() - start < 50) {
        CHECK(!next(60));
        CHECK(++turns < 10);
    }
    CHECK(rune_linux_display_wake_on_read(false));
    CHECK(rune_linux_display_wake_on_read(false));
    wl_event_queue_destroy(queue);
    rune_linux_close(host);
    rune_linux_group_end();
}

int main(void) {
    exercise();
    exercise();
    puts("Foreign Wayland queue, producer wake and idle checks passed.");
    return 0;
}

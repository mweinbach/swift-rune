// Window role creation and recreation, window/state/reveal_tests.rs.
#include "CRuneLinux.h"
#include "RuneNotifyLinuxFocus.h"
#include <string.h>
#include <SDL2/SDL.h>
#include <SDL2/SDL_syswm.h>
#include <stdio.h>
#include <stdlib.h>
#include <wayland-client.h>

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "Line %d: %s (%s)\n", __LINE__, #test, SDL_GetError()); \
        exit(EXIT_FAILURE); \
    } \
} while (0)

#if SDL_VERSION_ATLEAST(2, 0, 22) && defined(SDL_VIDEO_DRIVER_WAYLAND)
#define CAN_READ_TOPLEVEL
static struct wl_proxy *toplevel(RuneLinuxWindow *window) {
    SDL_Window *sdl = SDL_GetWindowFromID(rune_linux_id(window));
    SDL_SysWMinfo info = {0};
    SDL_VERSION(&info.version);
    CHECK(SDL_GetWindowWMInfo(sdl, &info) && info.subsystem == SDL_SYSWM_WAYLAND);
    return (struct wl_proxy *)info.info.wl.xdg_toplevel;
}

#endif

// Clicks on a hidden window must reach the host before SDL creates
// another role. Activation there shares the nonblocking open path.
static void notification(RuneLinuxWindow *window, const char *token) {
    uint32_t id = rune_linux_id(window);
    rune_notify_linux_window_visible(id, 1);
    rune_notify_linux_window_visible(id, 0);
    rune_notify_linux_bring_to_front(token);
    for (int i = 0; i < 128; ++i) {
        RuneLinuxEvent event;
        CHECK(rune_linux_next_event(100, &event) >= 0);
        if (event.kind == RuneLinuxNotificationActivation) {
            CHECK(event.windowID == id && !rune_linux_is_shown(window));
            if (token) CHECK(event.text && !strcmp(event.text, token));
            else CHECK(!event.text);
            rune_linux_free(event.text);
            return;
        }
        rune_linux_free(event.text);
    }
    CHECK(false);
}

static void run(bool cpu, bool focus) {
    RuneLinuxWindowOptions opts = {.width = 120, .height = 80, .borderless = true, .visible = false};
    RuneLinuxWindow *window = cpu ? rune_linux_open_cpu("Hidden CPU", opts) : rune_linux_open("Hidden GL", opts);
    CHECK(window);
    SDL_PumpEvents();
    CHECK(!rune_linux_is_shown(window) && !rune_linux_drag_target_visible(window));
#ifdef CAN_READ_TOPLEVEL
    CHECK(!toplevel(window));
#endif
    if (focus) rune_linux_focus(window); else rune_linux_show(window);
    SDL_PumpEvents();
    CHECK(rune_linux_is_shown(window) && rune_linux_drag_target_visible(window));
#ifdef CAN_READ_TOPLEVEL
    struct wl_proxy *shown = toplevel(window);
    CHECK(shown);
#endif
    if (rune_linux_click_through(window, 1)) {
        CHECK(rune_linux_is_shown(window) && !rune_linux_drag_target_visible(window));
        CHECK(rune_linux_click_through(window, 0));
    }
    rune_linux_show(window);
    SDL_PumpEvents();
#ifdef CAN_READ_TOPLEVEL
    CHECK(toplevel(window) == shown);
#endif
    rune_linux_hide(window);
    SDL_PumpEvents();
#ifdef CAN_READ_TOPLEVEL
    CHECK(!toplevel(window));
#endif
    CHECK(!rune_linux_is_shown(window) && !rune_linux_drag_target_visible(window));
    notification(window, focus ? "notification-instance" : NULL);
    rune_linux_show(window);
    SDL_PumpEvents();
    CHECK(rune_linux_is_shown(window) && rune_linux_drag_target_visible(window));
#ifdef CAN_READ_TOPLEVEL
    CHECK(toplevel(window));
#endif
    rune_linux_close(window);
}

int main(void) {
    SDL_SetHint("SDL_VIDEO_WAYLAND_ALLOW_LIBDECOR", "0");
    CHECK(rune_linux_group_begin());
    run(false, false);
    run(false, true);
    run(true, false);
    run(true, true);
    rune_linux_group_end();
    return EXIT_SUCCESS;
}

// Process and per-window app ids are set before X11 map and after each
// Wayland toplevel assignment. The runner inspects the Wayland client log.
#include "CRuneLinux.h"
#include <SDL2/SDL.h>
#include <SDL2/SDL_syswm.h>
#include <X11/Xutil.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(test) do { \
    if (!(test)) { \
        fprintf(stderr, "Line %d: %s (%s)\n", __LINE__, #test, SDL_GetError()); \
        exit(EXIT_FAILURE); \
    } \
} while (0)

static void check_class(RuneLinuxWindow *window, const char *app_id) {
    SDL_SysWMinfo info = {0};
    SDL_VERSION(&info.version);
    CHECK(SDL_GetWindowWMInfo(SDL_GetWindowFromID(rune_linux_id(window)), &info));
    if (info.subsystem != SDL_SYSWM_X11) return;
    XClassHint hint = {0};
    CHECK(XGetClassHint(info.info.x11.display, info.info.x11.window, &hint));
    CHECK(!strcmp(hint.res_class, app_id) && !strcmp(hint.res_name, app_id));
    XFree(hint.res_name);
    XFree(hint.res_class);
}

int main(void) {
    SDL_SetHint("SDL_VIDEO_WAYLAND_ALLOW_LIBDECOR", "0");
    CHECK(rune_linux_group_begin());
    RuneLinuxWindowOptions opts = {.width = 120, .height = 80, .borderless = true, .visible = false};
    RuneLinuxWindow *first = rune_linux_open("First", opts);
    RuneLinuxWindow *second = rune_linux_open_cpu("Second", opts);
    CHECK(first && second);
    char temporary[] = "dev.example.First";
    rune_linux_set_app_id(first, temporary);
    temporary[0] = 'X';
    rune_linux_set_app_id(second, "dev.example.Second");
    for (int i = 0; i < 2; i++) {
        check_class(first, "dev.example.First");
        check_class(second, "dev.example.Second");
        rune_linux_show(first);
        rune_linux_show(second);
        SDL_PumpEvents();
        check_class(first, "dev.example.First");
        check_class(second, "dev.example.Second");
        rune_linux_hide(first);
        rune_linux_hide(second);
        SDL_PumpEvents();
    }
    rune_linux_close(second);
    rune_linux_close(first);
    rune_linux_group_end();
    return EXIT_SUCCESS;
}

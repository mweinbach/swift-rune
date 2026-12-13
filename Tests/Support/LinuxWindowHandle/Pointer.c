#include "CRuneLinux.h"
#include <SDL2/SDL.h>
#include <SDL2/SDL_syswm.h>
#include <X11/extensions/XTest.h>
#include <math.h>
#include <stdio.h>

#define CHECK(test) do { if (!(test)) { fprintf(stderr, "%s:%d: %s (%s)\n", __FILE__, __LINE__, #test, SDL_GetError()); ok = false; goto cleanup; } } while (0)

static bool relative(uint32_t id, int dx, int dy) {
    const uint32_t start = SDL_GetTicks();
    RuneLinuxEvent ev;
    while (SDL_GetTicks() - start < 1500) {
        if (rune_linux_next_event(10, &ev) <= 0) continue;
        rune_linux_free(ev.text);
        if (ev.kind == RuneLinuxRelativeMotion && ev.windowID == id && !ev.active &&
            ev.dx == dx && ev.dy == dy) return true;
    }
    return false;
}

static bool probe(bool cpu) {
    RuneLinuxWindowOptions options = {.width = 230, .height = 172, .visible = true};
    RuneLinuxWindow *window = cpu ? rune_linux_open_cpu("Motion", options) : rune_linux_open("Motion", options);
    if (!window) return false;
    const uint32_t id = rune_linux_id(window);
    SDL_Window *sdl = SDL_GetWindowFromID(id);
    bool ok = true;
    SDL_SysWMinfo wm;
    SDL_VERSION(&wm.version);
    CHECK(SDL_GetWindowWMInfo(sdl, &wm) && wm.subsystem == SDL_SYSWM_X11);
    Display *display = wm.info.x11.display;
    Window surface = wm.info.x11.window;
    XSetInputFocus(display, surface, RevertToPointerRoot, CurrentTime);
    XSync(display, False);
    SDL_PumpEvents();
    CHECK(!rune_linux_x11_pointer_position(window, NAN, 2));
    CHECK(!rune_linux_x11_pointer_position(window, 42, INFINITY));
    CHECK(rune_linux_x11_pointer_position(window, 35.25, 60.75));
    Window root, child;
    int root_x, root_y, x, y;
    unsigned buttons;
    CHECK(XQueryPointer(display, surface, &root, &child, &root_x, &root_y, &x, &y, &buttons));
    CHECK(x == 35 && y == 61);
    float drop_x, drop_y;
    CHECK(!rune_linux_x11_drop_point(NULL, &drop_x, &drop_y));
    CHECK(!rune_linux_x11_drop_point(window, NULL, &drop_y));
    CHECK(rune_linux_x11_drop_point(window, &drop_x, &drop_y));
    CHECK(drop_x == 35 && drop_y == 61);
    // The live position advances while SDL's local event queue stays unpumped.
    XWarpPointer(display, None, surface, 0, 0, 0, 0, 71, 96);
    CHECK(rune_linux_x11_drop_point(window, &drop_x, &drop_y));
    CHECK(drop_x == 71 && drop_y == 96);
    SDL_PumpEvents();
    CHECK(!rune_linux_x11_pointer_grab(window, 2));
    CHECK(rune_linux_x11_pointer_grab(window, 1));
    CHECK(rune_linux_x11_raw_motion(window, 1));
    CHECK(rune_linux_x11_raw_motion(window, 1));
    CHECK(XTestFakeRelativeMotionEvent(display, 5, -7, CurrentTime));
    XSync(display, False);
    CHECK(relative(id, 5, -7));
    CHECK(rune_linux_x11_raw_motion(window, 0));
    CHECK(rune_linux_x11_pointer_grab(window, 0));
    CHECK(rune_linux_x11_raw_motion(window, 1));
    // Destruction with a live reader must interrupt its blocking poll.
cleanup:
    rune_linux_close(window);
    return ok;
}

int main(void) {
    if (!probe(true) || !probe(false)) return 1;
    puts("X11 pointer positioning, confinement, raw XI2 movement and reader teardown passed.");
    return 0;
}

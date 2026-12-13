/* Exercise the private XI2 watcher on one output, including click-through
 * motion, packet coalescing, switching policies and unmapping. */
#include "CRuneLinux.h"
#include <SDL.h>
#include <X11/Xlib.h>
#include <X11/extensions/XTest.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>

static RuneLinuxOverlay *panel;
static int moves, x, y, redraws;
static int receive(void *context, const RuneOverlayEvent *event) {
    (void)context;
    if (event->kind == RuneOverlayDraw) redraws++;
    if (event->kind != RuneOverlayFollow) return 0;
    double px, py;
    assert(rune_overlay_pointer_projected(panel, &px, &py));
    moves++;
    x = (int)px + 10;
    y = (int)py + 12;
    rune_overlay_follow_move(panel, x, y);
    return 1;
}

static void pump(void) {
    for (int i = 0; i < 24; i++) { rune_overlay_pump(); SDL_Delay(3); }
}

int main(int argc, char **argv) {
    assert(argc == 2 && !strcmp(argv[1], "--private-display"));
    assert(!SDL_Init(SDL_INIT_VIDEO) && !strcmp(SDL_GetCurrentVideoDriver(), "x11"));
    Display *display = XOpenDisplay(NULL);
    assert(display);
    panel = rune_overlay_new("Follow cursor", 0, NULL, receive);
    assert(panel);
    RuneOverlayRect bounds;
    rune_overlay_monitor(panel, 0, 0, NULL, &bounds);
    assert(bounds.width >= 500 && bounds.height >= 350);
    RuneOverlayRect initial = {20, 20, 100, 40};
    rune_overlay_place(panel, initial, 0, RuneOverlayFollowMotion);
    rune_overlay_input(panel, 0, NULL, 0);
    rune_overlay_show(panel, 1, 0);
    pump();
    assert(rune_overlay_x11_input(panel, 0, NULL, 0));
    const int before = redraws;
    for (int i = 0; i < 100; ++i)
        assert(XTestFakeMotionEvent(display, 0, 200 + i, 100 + i, CurrentTime));
    XSync(display, False);
    pump();
    assert(moves == 1 && x == 309 && y == 211);
    int32_t left, top, ox, oy;
    assert(rune_overlay_origin(panel, &left, &top, &ox, &oy));
    assert(left == x && top == y);
    assert(redraws == before);
    /* AllowOverflow keeps its signed offset on either edge. A move-only
     * update must not shift the saved anchor to the panel's new position. */
    rune_overlay_follow_move(panel, -24, -5);
    pump();
    assert(rune_overlay_origin(panel, &left, &top, &ox, &oy));
    assert(left == -24 && top == -5 && rune_overlay_monitor_index(panel) == 0);
    rune_overlay_follow_move(panel, bounds.width + 10, bounds.height + 12);
    pump();
    assert(rune_overlay_origin(panel, &left, &top, &ox, &oy));
    assert(left == bounds.width + 10 && top == bounds.height + 12 && rune_overlay_monitor_index(panel) == 0);
    rune_overlay_place(panel, initial, 0, RuneOverlayFollowDisplay);
    assert(XTestFakeMotionEvent(display, 0, 330, 180, CurrentTime));
    XSync(display, False);
    pump();
    assert(moves == 1);
    rune_overlay_place(panel, initial, 0, RuneOverlayFollowMotion);
    rune_overlay_show(panel, 0, 0);
    assert(XTestFakeMotionEvent(display, 0, 380, 220, CurrentTime));
    XSync(display, False);
    pump();
    assert(moves == 1);
    rune_overlay_free(panel);
    XCloseDisplay(display);
    SDL_Quit();
    puts("X11 cursor overlay moved once for 100 samples without drawing");
}

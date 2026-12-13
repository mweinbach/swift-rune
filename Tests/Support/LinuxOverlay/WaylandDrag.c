// SPDX-License-Identifier: MIT
/* Only run via wayland-drag.sh. XTest drives a private Sway seat through
 * its own disposable X server. Both Rune panels are native layer roles. */
#include "CRuneLinux.h"
#include "RuneDesktopServices.h"
#include <GL/gl.h>
#include <X11/extensions/XTest.h>
#include <SDL.h>
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

static Display *seat;
static RuneLinuxOverlay *source, *target;
static RuneLinuxDrag *driver;
static RuneOverlayDrop *drop;
static int pressed, began, entered, committed, ask, mixed;
static const char uris[] = "file:///tmp/Overlay%20file\r\n";
static const char text[] = "payload π";

static int receive(void *user, const RuneOverlayEvent *event) {
    RuneLinuxOverlay *panel = *(RuneLinuxOverlay **)user;
    if (event->kind == RuneOverlayDraw) {
        glClearColor(panel == source, panel == target, 0, 1);
        glClear(GL_COLOR_BUFFER_BIT);
        assert(rune_overlay_present(panel));
        return 1;
    }
    if (panel != source) return 0;
    if (event->kind == RuneOverlayButton) pressed = event->active;
    if (event->kind != RuneOverlayMotion || !pressed || began) return 0;
    RuneMimeData *offer = rune_mime_create();
    assert(offer);
    assert(rune_mime_add(offer, "text/uri-list", (const uint8_t *)uris, sizeof uris - 1));
    if (mixed) assert(rune_mime_add(offer, "text/plain;charset=utf-8", (const uint8_t *)text, sizeof text - 1));
    static const uint8_t pixels[] = {255,0,0,255,0,255,0,128};
    RuneLinuxDragPreview icon = {pixels, sizeof pixels, 2, 1, 16, 8, 1, 1};
    began = rune_linux_drag_begin_with_preview(driver, offer, ask ? 19 : 1, 1, &icon);
    return began;
}

static uint32_t destination(void *unused, const RuneOverlayDropEvent *event) {
    assert(event->phase != RuneGtkDropLeave);
    assert(!!event->has_alternate_text == mixed);
    if (ask) assert((event->allowed & 19u) == 19u);
    assert(!event->text && (event->allowed & 1));
    if (event->phase == RuneGtkDropEnter) {
        assert(!event->alternate_text && !event->alternate_count);
        assert(event->count == sizeof uris - 1 && !memcmp(event->bytes, uris, sizeof uris - 1));
        assert(!entered);
        entered = 1;
    }
    if (event->phase == RuneGtkDropCommit) {
        assert(entered && !committed);
        assert(event->selected == (ask ? 16u : 1u));
        assert(event->count == sizeof uris - 1 && !memcmp(event->bytes, uris, sizeof uris - 1));
        if (mixed) assert(event->alternate_count == sizeof text - 1 &&
                          !memcmp(event->alternate_text, text, sizeof text - 1));
        committed = 1;
    }
    return ask ? 16 : 1;
}

static void panel(RuneLinuxOverlay **p, int x) {
    *p = rune_overlay_new(x ? "Drop" : "Drag", 0, p, receive);
    assert(*p && rune_overlay_backend(*p) == RuneOverlayLayer);
    RuneOverlayRect bounds;
    rune_overlay_monitor(*p, 0, 0, NULL, &bounds);
    RuneOverlayLayerGeometry geometry = {.layer=3, .anchor=5, .width=180, .height=100, .left=x};
    rune_overlay_place_layer(*p, &geometry);
    rune_overlay_input(*p, 1, NULL, 0);
    rune_overlay_show(*p, 1, 0);
}

static void pump(void) {
    for (int i=0; i<15; i++) { rune_overlay_pump(); SDL_Delay(3); }
}
static void gesture(void) {
    began = committed = pressed = entered = 0;
    XTestFakeMotionEvent(seat, 0, 50, 50, CurrentTime);
    XSync(seat, False);
    pump();
    XTestFakeButtonEvent(seat, 1, True, CurrentTime);
    XSync(seat, False);
    pump();
    assert(pressed);
    XTestFakeMotionEvent(seat, 0, 85, 55, CurrentTime);
    XSync(seat, False);
    pump();
    assert(began);
    XTestFakeMotionEvent(seat, 0, 320, 50, CurrentTime);
    XSync(seat, False);
    for (int i=0; i<20 && !entered; ++i) pump();
    assert(entered);
    XTestFakeMotionEvent(seat, 0, 330, 55, CurrentTime);
    XSync(seat, False);
    pump();
    XTestFakeButtonEvent(seat, 1, False, CurrentTime);
    XSync(seat, False);
    for (int i=0; i<20 && !committed; ++i) pump();
    assert(committed);
    if (ask) {
        pump();
        assert(rune_linux_drag_poll(driver) == -1);
        rune_linux_overlay_drop_finish(drop, ask == 2 ? 0 : 2);
    }
    int outcome = -1;
    for (int i=0; i<20 && outcome == -1; ++i) {
        pump();
        outcome = rune_linux_drag_poll(driver);
    }
    assert(outcome == (ask == 2 ? RUNE_DRAG_NOT_ACCEPTED : ask ? 2 : 1));
}

int main(int argc, char **argv) {
    struct stat st;
    const char *runtime = getenv("XDG_RUNTIME_DIR"), *display = getenv("WAYLAND_DISPLAY");
    if (argc != 4 || strcmp(argv[1],"--private-sway") || !runtime || !display ||
        strncmp(display,"wayland-",8) || strchr(display,'/') || strcmp(argv[2],runtime) ||
        stat(runtime,&st) || (st.st_mode & 077) ||
        argv[3][0] != ':' || getenv("DISPLAY") || !getenv("SWAYSOCK") || strncmp(getenv("SWAYSOCK"), runtime, strlen(runtime))) return 2;
    seat = XOpenDisplay(argv[3]);
    assert(seat);
    assert(!SDL_Init(SDL_INIT_VIDEO) && !strcmp(SDL_GetCurrentVideoDriver(),"wayland"));
    panel(&source, 0);
    panel(&target, 265);
    driver = rune_linux_overlay_drag_open(rune_overlay_drag_widget(source));
    drop = rune_linux_overlay_drop_open(rune_overlay_drag_widget(target), &driver, destination);
    assert(driver && drop);
    pump();
    gesture();
    mixed = 1;
    gesture();
    ask = 1; // Keep the drag alive until a deferred Move response.
    gesture();
    ask = 2; // A deferred cancellation must reach the source as rejected.
    gesture();
    rune_linux_overlay_drop_close(drop);
    rune_linux_drag_close(driver);
    rune_overlay_free(target);
    rune_overlay_free(source);
    rune_overlay_globals_end();
    SDL_Quit();
    XCloseDisplay(seat);
    puts("Wayland overlay drag preview, URI, mixed text and deferred operation passed");
}

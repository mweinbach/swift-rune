/* Run under an isolated Xvfb. Exercise the same key and text path used by
 * Wayland layer surfaces, including IME cancellation and independent physical
 * scancodes. See keyboard.sh for build and launch instructions. */
#include "CRuneLinux.h"
#include "LinuxEvdevKeys.h"
#include <X11/Xlib.h>
#include <X11/keysym.h>
#include <X11/extensions/XTest.h>
#include <X11/extensions/shape.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>

static int raw, marked, committed;
static unsigned shortcut_mods;
static char text[128];

static int receive(void *user, const RuneOverlayEvent *event) {
    (void)user;
    switch (event->kind) {
    case RuneOverlayKey:
        if (event->active && event->code == XK_q) {
            assert(event->keycode == 'q');
            assert(event->scan == SDL_SCANCODE_Q);
            shortcut_mods = event->modifiers;
            raw++;
            return 1;
        }
        break;
    case RuneOverlayText:
        assert(event->text && strlen(event->text) + strlen(text) < sizeof text);
        strcat(text, event->text);
        committed++;
        return 1;
    case RuneOverlayPreedit:
        if (event->text && *event->text) {
            assert(event->start >= 0 && (size_t)event->start <= strlen(event->text));
            marked++;
        }
        return 1;
    default: break;
    }
    return 0;
}

static void pump(void) {
    for (int i = 0; i < 16; ++i) { rune_overlay_pump(); SDL_Delay(3); }
}
static void key(Display *d, KeySym sym, int down) {
    KeyCode code = XKeysymToKeycode(d, sym);
    assert(code);
    XTestFakeKeyEvent(d, code, down, CurrentTime);
}
static void tap(Display *d, KeySym sym) {
    key(d, sym, True);
    key(d, sym, False);
    XSync(d, False);
    pump();
}
static void start_unicode(Display *d) {
    key(d, XK_Control_L, True);
    key(d, XK_Shift_L, True);
    tap(d, XK_u);
    key(d, XK_Shift_L, False);
    key(d, XK_Control_L, False);
    tap(d, XK_f);
}

int main(void) {
    assert(rune_evdev_scancode(KEY_RO) == SDL_SCANCODE_INTERNATIONAL1);
    assert(rune_evdev_scancode(KEY_BACK) == SDL_SCANCODE_AC_BACK);
    assert(rune_evdev_scancode(KEY_PLAYPAUSE) == SDL_SCANCODE_AUDIOPLAY);
    assert(rune_evdev_scancode(KEY_FASTFORWARD) == SDL_SCANCODE_AUDIOFASTFORWARD);
    assert(rune_evdev_scancode(KEY_F24) == SDL_SCANCODE_F24);
    assert(rune_evdev_scancode(UINT32_MAX) == SDL_SCANCODE_UNKNOWN);
    assert(!SDL_Init(SDL_INIT_VIDEO) && !strcmp(SDL_GetCurrentVideoDriver(), "x11"));
    RuneLinuxOverlay *overlay = rune_overlay_new("Keyboard probe", 0, NULL, receive);
    assert(overlay && rune_overlay_has_keys(overlay));
    RuneOverlayRect bounds;
    rune_overlay_monitor(overlay, 0, 0, NULL, &bounds);
    rune_overlay_place(overlay, (RuneOverlayRect){20, 20, 220, 80}, 0, 0);
    rune_overlay_input(overlay, 1, NULL, 0);
    rune_overlay_show(overlay, 1, 0);
    pump();
    rune_overlay_focus(overlay);
    pump();
    Display *display = XOpenDisplay(NULL);
    assert(display);
    RuneOverlayRect region = {20, 9, 21, 20};
    Window xid = rune_overlay_xid(overlay);
    assert(xid && rune_overlay_x11_input(overlay, 0, &region, 1));
    int count, order;
    XRectangle *rects = XShapeGetRectangles(display, xid, ShapeInput, &count, &order);
    assert(rects && count == 1);
    assert(rects[0].x == 20 && rects[0].y == 9 && rects[0].width == 21 && rects[0].height == 20);
    XFree(rects);
    assert(rune_overlay_x11_input(overlay, 0, NULL, 0));
    rects = XShapeGetRectangles(display, xid, ShapeInput, &count, &order);
    assert(count == 0);
    if (rects) XFree(rects);
    assert(rune_overlay_x11_input(overlay, 1, NULL, 0));
    rects = XShapeGetRectangles(display, xid, ShapeInput, &count, &order);
    assert(rects && count == 1 && rects[0].width >= 220);
    XFree(rects);
    rune_overlay_ime_purpose(overlay, 2);
    rune_overlay_ime_allow(overlay, 1);
    rune_overlay_ime_cursor(overlay, 12, 6, 1, 15);
    tap(display, XK_q);
    assert(raw == 1 && committed == 0);
    key(display, XK_Alt_L, True);
    tap(display, XK_q);
    key(display, XK_Alt_L, False);
    assert(raw == 2 && (shortcut_mods & RuneLinuxAlt) && !(shortcut_mods & RuneLinuxXkbMeta));
    key(display, XK_Super_L, True);
    tap(display, XK_q);
    key(display, XK_Super_L, False);
    assert(raw == 3 && (shortcut_mods & RuneLinuxSuper) && !(shortcut_mods & RuneLinuxHyper));
    tap(display, XK_a);
    assert(committed == 1 && !strcmp(text, "a"));
    start_unicode(display);
    tap(display, XK_6);
    tap(display, XK_Return);
    assert(marked > 0 && committed == 2 && !strcmp(text, "aö"));
    start_unicode(display);
    rune_overlay_ime_reset(overlay);
    rune_overlay_ime_allow(overlay, 0);
    tap(display, XK_b);
    assert(committed == 3 && !strcmp(text, "aöb"));
    rune_overlay_ime_allow(overlay, 1);
    start_unicode(display);
    rune_overlay_show(overlay, 0, 0);
    pump();
    assert(committed == 3);
    rune_overlay_free(overlay);
    XCloseDisplay(display);
    SDL_Quit();
    puts("Standalone keys, consumed shortcuts, IME composition, cancellation and hiding passed");
}

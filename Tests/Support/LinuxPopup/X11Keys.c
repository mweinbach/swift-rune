/* Exercise the actual popup X connection, XKB mapping and native event queue.
 * This fixture belongs on an isolated X server (Tests/Support/LinuxPopup/run.sh). */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <X11/keysym.h>
#include "LinuxPopupX11.c"

/* Each packet is drained synchronously. No SDL rescheduling is expected. */
void rune_linux_wake(uint32_t id, uint32_t type) { (void)id; (void)type; assert(0); }

static RuneLinuxEvent take(RuneLinuxPopup *popup, int expected) {
    RuneLinuxEvent ev;
    assert(rune_linux_popup_next(popup, &ev));
    assert((int)ev.kind == expected);
    return ev;
}

static void packet(RuneLinuxPopup *popup, XEvent *e, long mask) {
    Display *display = popup->group->x->display;
    e->xany.window = popup->x->window;
    e->xany.display = display;
    assert(XSendEvent(display, e->xany.window, False, mask, e));
    XSync(display, False);
    popup_x11_pump(popup->group);
}

static void stroke(RuneLinuxPopup *popup, KeySym name, unsigned modifiers,
                   SDL_Scancode expected, SDL_Keycode logical, const char *text) {
    Display *display = popup->group->x->display;
    XEvent ev = {0};
    ev.xkey.type = KeyPress;
    ev.xkey.keycode = XKeysymToKeycode(display, name);
    ev.xkey.state = modifiers;
    assert(ev.xkey.keycode != 0);
    for (int k = 0; k < 2; k++) {
        packet(popup, &ev, KeyPressMask);
        RuneLinuxEvent got = take(popup, RuneLinuxKey);
        assert(got.scan == (int)expected && got.code == logical && got.active);
        assert(got.repeated == (k == 1) && got.modifiers == mods(popup->group->x, modifiers));
        if (text) {
            RuneLinuxEvent typed = take(popup, RuneLinuxText);
            assert(typed.text && !strcmp(text, typed.text) && typed.repeated == got.repeated);
            SDL_free(typed.text);
        }
        assert(!popup->count);
    }
    ev.xkey.type = KeyRelease;
    packet(popup, &ev, KeyReleaseMask);
    RuneLinuxEvent up = take(popup, RuneLinuxKey);
    assert(!up.active && !up.repeated && up.scan == (int)expected && !popup->count);
}

int main(void) {
    assert(SDL_Init(SDL_INIT_VIDEO) == 0);
    Display *display = XOpenDisplay(NULL);
    assert(display);
    struct PopupX11Group host = { .display = display, .root = DefaultRootWindow(display) };
    host.masks = x11_masks(display);
    assert((mods(&host, Mod1Mask) & RuneLinuxAlt) != 0);
    assert((mods(&host, Mod4Mask) & RuneLinuxSuper) != 0);
    struct PopupX11 role = { .window = XCreateSimpleWindow(display, host.root, 0, 0, 50, 50, 0, 0, 0) };
    RuneLinuxPopupGroup group = { .x = &host };
    RuneLinuxPopup popup = { .x = &role, .group = &group, .configuration.scale = 1 };
    group.first = &popup;
    XSelectInput(display, role.window, KeyPressMask | KeyReleaseMask | FocusChangeMask);
    XMapWindow(display, role.window);
    XSync(display, False);
    assert(XGrabKeyboard(display, role.window, False, GrabModeAsync, GrabModeAsync, CurrentTime) == GrabSuccess);

    stroke(&popup, XK_Escape, 0, SDL_SCANCODE_ESCAPE, SDLK_ESCAPE, NULL);
    stroke(&popup, XK_Down, 0, SDL_SCANCODE_DOWN, SDLK_DOWN, NULL);
    stroke(&popup, XK_Return, 0, SDL_SCANCODE_RETURN, SDLK_RETURN, NULL);
    stroke(&popup, XK_Tab, ShiftMask, SDL_SCANCODE_TAB, SDLK_TAB, NULL);
    stroke(&popup, XK_space, 0, SDL_SCANCODE_SPACE, SDLK_SPACE, " ");
    stroke(&popup, XK_c, ControlMask, SDL_SCANCODE_C, SDLK_c, NULL);
    stroke(&popup, XK_a, 0, SDL_SCANCODE_A, SDLK_a, "a");
    stroke(&popup, XK_a, ShiftMask, SDL_SCANCODE_A, SDLK_a, "A");
    stroke(&popup, XK_a, LockMask, SDL_SCANCODE_A, SDLK_a, "A");
    stroke(&popup, XK_a, LockMask | ShiftMask, SDL_SCANCODE_A, SDLK_a, "a");
    stroke(&popup, XK_1, ShiftMask | LockMask, SDL_SCANCODE_1, SDLK_EXCLAIM, "!");
    popup_key(&popup, 0x010020ac, 18, mods(&host, Mod5Mask), true, false);
    popup_text(&popup, "\xe2\x82\xac", mods(&host, Mod5Mask), false);
    RuneLinuxEvent euro = take(&popup, RuneLinuxKey);
    assert(euro.scan == SDL_SCANCODE_E && (euro.modifiers & RuneLinuxAltGr));
    RuneLinuxEvent typed = take(&popup, RuneLinuxText);
    assert(!strcmp(typed.text, "\xe2\x82\xac"));
    SDL_free(typed.text);

    XUngrabKeyboard(display, CurrentTime);
    XSync(display, False);
    popup_x11_pump(&group);
    assert(!popup.done);
    for (int mode = 0; mode <= 3; mode++) {
        for (int detail = 0; detail <= 7; detail++) {
            XEvent ev = {0};
            ev.xfocus.type = FocusOut;
            ev.xfocus.mode = mode;
            ev.xfocus.detail = detail;
            popup.done = false;
            packet(&popup, &ev, FocusChangeMask);
            bool expected = (mode == 0 || mode == 3) && (detail == 0 || detail == 1 || detail == 3 || detail == 4);
            assert(popup.done == expected);
        }
    }
    XDestroyWindow(display, role.window);
    XCloseDisplay(display);
    SDL_Quit();
    puts("X11 keyboard grab, key repeat, XKB modifiers, text and 32 focus transitions passed");
    return 0;
}

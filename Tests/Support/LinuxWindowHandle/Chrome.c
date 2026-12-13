// Exercise the same bounded properties and event flow the Swift host uses.
#include "CRuneLinux.h"
#include <SDL2/SDL.h>
#include <SDL2/SDL_syswm.h>
#include <X11/Xatom.h>
#include <assert.h>
#include <stdio.h>

static void x11(RuneLinuxWindow *window) {
    SDL_SysWMinfo info = {0};
    SDL_VERSION(&info.version);
    uint32_t id = rune_linux_id(window);
    assert(SDL_GetWindowWMInfo(SDL_GetWindowFromID(id), &info));
    Display *display = info.info.x11.display;
    Window xid = info.info.x11.window;
    Atom allowed = XInternAtom(display, "_NET_WM_ALLOWED_ACTIONS", False);
    Atom edges = XInternAtom(display, "_GTK_EDGE_CONSTRAINTS", False);
    Atom extents = XInternAtom(display, "_NET_FRAME_EXTENTS", False);
    Atom minimize = XInternAtom(display, "_NET_WM_ACTION_MINIMIZE", False);
    unsigned long values[] = {8, 8, 24, 8, 0, 0, 0, 0, 0};
    XChangeProperty(display, xid, allowed, XA_ATOM, 32, PropModeReplace, (unsigned char *)&minimize, 1);
    XChangeProperty(display, xid, extents, XA_CARDINAL, 32, PropModeReplace, (unsigned char *)values, 4);
    unsigned long constraints = 5;
    XChangeProperty(display, xid, edges, XA_CARDINAL, 32, PropModeReplace, (unsigned char *)&constraints, 1);
    XSync(display, False);

    bool changed = false;
    for (int i = 0; i < 100 && !changed; i++) {
        RuneLinuxEvent event = {0};
        if (!rune_linux_next_event(10, &event)) continue;
        changed = event.kind == RuneLinuxChromeChanged && event.windowID == id;
        rune_linux_free(event.text);
    }
    assert(changed);
    RuneLinuxChrome chrome;
    rune_linux_chrome_read(window, &chrome);
    assert(chrome.valid && chrome.x11 && !chrome.wayland && !chrome.decorated && chrome.resizable);
    assert(chrome.allowed.count == 1 && chrome.allowed.values[0] == minimize && chrome.minimize_atom == minimize);
    assert(chrome.extents.count == 4 && chrome.extents.values[2] == 24);
    assert(chrome.client_edges.count == 1 && chrome.client_edges.values[0] == 5);
    assert(chrome.width == 270 && chrome.height == 195);
    rune_linux_chrome_release(&chrome);
    assert(!chrome.valid && !chrome.extents.reply && !chrome.allowed.values);

    // Wrong types and overlong fixed-size properties must never be decoded.
    XChangeProperty(display, xid, allowed, XA_CARDINAL, 32, PropModeReplace, (unsigned char *)values, 1);
    XChangeProperty(display, xid, extents, XA_CARDINAL, 32, PropModeReplace, (unsigned char *)values, 9);
    XChangeProperty(display, xid, edges, XA_CARDINAL, 32, PropModeReplace, (unsigned char *)values, 5);
    XSync(display, False);
    rune_linux_chrome_read(window, &chrome);
    assert(chrome.x11 && !chrome.allowed.reply && !chrome.extents.reply && !chrome.client_edges.reply);
    rune_linux_chrome_release(&chrome);
    rune_linux_chrome_release(&chrome);
}

static void cursors(void) {
    // SDL shares cursor visibility and the active handle across all windows on the display.
    SDL_Cursor *arrow = SDL_GetDefaultCursor();
    assert(arrow);
    const int kinds[] = {
        RuneLinuxCursorHand, RuneLinuxCursorText, RuneLinuxCursorNo, RuneLinuxCursorMove,
        RuneLinuxCursorColumn, RuneLinuxCursorRow, RuneLinuxCursorCross, RuneLinuxCursorNWSE,
        RuneLinuxCursorNESW, RuneLinuxCursorProgress, RuneLinuxCursorWait
    };
    void *old = NULL;
    for (unsigned i = 0; i < sizeof(kinds) / sizeof(*kinds); ++i) {
        void *cursor = rune_linux_set_cursor(kinds[i]);
        assert(SDL_ShowCursor(SDL_QUERY) == SDL_ENABLE);
        assert(SDL_GetCursor() == (cursor ? cursor : arrow));
        rune_linux_free_cursor(old);
        old = cursor;
    }
    assert(!rune_linux_set_cursor(RuneLinuxCursorHidden));
    assert(SDL_ShowCursor(SDL_QUERY) == SDL_DISABLE);
    const uint8_t pixels[] = {255,0,0,255, 0,0,0,0, 0,255,0,128, 0,0,255,255};
    void *custom = rune_linux_set_image_cursor(pixels, 2, 2, 4, 4, 1, 1);
    rune_linux_free_cursor(old);
    assert(custom && SDL_GetCursor() == custom && SDL_ShowCursor(SDL_QUERY) == SDL_ENABLE);
    assert(!rune_linux_set_image_cursor(pixels, 2, 2, 2, 2, 2, 1));
    assert(SDL_GetCursor() == arrow);
    rune_linux_free_cursor(custom);
    assert(!rune_linux_set_image_cursor(NULL, 2, 2, 4, 4, 1, 1));
    assert(!rune_linux_set_image_cursor(pixels, INT32_MAX, 1, 2, 2, 0, 0));
    assert(!rune_linux_set_cursor(RuneLinuxCursorDefault) && SDL_GetCursor() == arrow);
}

int main(void) {
    assert(rune_linux_group_begin());
    RuneLinuxWindowOptions options = {.width = 270, .height = 195, .borderless = true,
                                      .resizable = true, .visible = true};
    int manager = rune_linux_decoration_manager();
    RuneLinuxWindow *window = rune_linux_open("Rune chrome", options);
    assert(window);
    if (rune_linux_is_x11()) {
        assert(manager == -1);
        assert(rune_linux_toplevel_version(window) == 0);
        x11(window);
    } else {
        assert(rune_linux_is_wayland() && (manager == 0 || manager == 1));
        RuneLinuxChrome chrome;
        rune_linux_chrome_read(window, &chrome);
        assert(chrome.valid && chrome.wayland && !chrome.decorated && !chrome.x11);
        rune_linux_chrome_release(&chrome);
        uint32_t version = rune_linux_toplevel_version(window);
        assert(version > 0);
        rune_linux_hide(window);
        assert(rune_linux_toplevel_version(window) == 0);
        rune_linux_show(window);
        assert(rune_linux_toplevel_version(window) == version);
    }
    cursors();
    rune_linux_close(window);

    options.borderless = false;
    RuneLinuxWindow *decorated = rune_linux_open("Rune decorated", options);
    assert(decorated);
    RuneLinuxChrome chrome;
    rune_linux_chrome_read(decorated, &chrome);
    assert(chrome.valid && chrome.decorated && chrome.resizable);
    assert(chrome.wayland == rune_linux_is_wayland() && chrome.x11 == rune_linux_is_x11());
    rune_linux_chrome_release(&chrome);
    assert(!chrome.valid && !chrome.allowed.reply);
    rune_linux_close(decorated);
    rune_linux_group_end();
    printf("Linux chrome property and frame flow passed (xdg-decoration %d)\n", manager);
    return 0;
}

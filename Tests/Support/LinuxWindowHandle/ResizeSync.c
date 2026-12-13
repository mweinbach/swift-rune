// Xvfb has no window manager. Send a real EWMH sync request and configure
// to one of two Rune windows, then check the counter on the X server.
#include "CRuneLinux.h"
#include <SDL2/SDL.h>
#include <SDL2/SDL_syswm.h>
#include <GL/gl.h>
#include <X11/Xatom.h>
#include <X11/extensions/sync.h>
#include <assert.h>
#include <stdio.h>

int main(void) {
    assert(rune_linux_group_begin());
    RuneLinuxWindowOptions options = {.width = 160, .height = 100, .resizable = true, .visible = true};
    RuneLinuxWindow *first = rune_linux_open("First", options);
    RuneLinuxWindow *target = rune_linux_open("Target", options);
    assert(first && target && rune_linux_is_x11());

    SDL_SysWMinfo info = {0};
    SDL_VERSION(&info.version);
    assert(SDL_GetWindowWMInfo(SDL_GetWindowFromID(rune_linux_id(target)), &info));
    Display *display = info.info.x11.display;
    Window xid = info.info.x11.window;
    Atom sync = XInternAtom(display, "_NET_WM_SYNC_REQUEST", True);
    Atom counterAtom = XInternAtom(display, "_NET_WM_SYNC_REQUEST_COUNTER", True);
    Atom protocols = XInternAtom(display, "WM_PROTOCOLS", True);
    Atom close = XInternAtom(display, "WM_DELETE_WINDOW", True);
    assert(sync && counterAtom && protocols && close);

    Atom *atoms;
    int count, syncCount = 0, closeCount = 0;
    assert(XGetWMProtocols(display, xid, &atoms, &count));
    for (int i = 0; i < count; ++i) {
        syncCount += atoms[i] == sync;
        closeCount += atoms[i] == close;
    }
    XFree(atoms);
    assert(syncCount == 1 && closeCount == 1);

    Atom actual;
    int format;
    unsigned long length, extra;
    unsigned char *property;
    assert(XGetWindowProperty(display, xid, counterAtom, 0, 1, False, XA_CARDINAL, &actual,
                              &format, &length, &extra, &property) == Success);
    assert(actual == XA_CARDINAL && format == 32 && length == 1);
    XSyncCounter counter = *(unsigned long *)property;
    XFree(property);
    XSyncValue value;
    assert(XSyncQueryCounter(display, counter, &value) && XSyncValueIsZero(value));

    XEvent message = {.xclient = {.type = ClientMessage, .window = xid, .display = display,
                                  .message_type = protocols, .format = 32}};
    message.xclient.data.l[0] = sync;
    message.xclient.data.l[1] = 1234;
    message.xclient.data.l[2] = -22;
    message.xclient.data.l[3] = -333;
    assert(XSendEvent(display, xid, False, NoEventMask, &message));
    XResizeWindow(display, xid, 280, 190);
    XSync(display, False);

    bool requested = false, paired = false;
    uint64_t deadline = SDL_GetTicks64() + 3000;
    while (!paired && SDL_GetTicks64() < deadline) {
        RuneLinuxEvent event;
        int result = rune_linux_next_event(10, &event);
        assert(result >= 0);
        if (!result) continue;
        if (event.kind == RuneLinuxSyncRequest) {
            assert(event.windowID == rune_linux_id(target));
            assert(event.resize.data[1] == 1234);
            assert((int32_t)event.resize.data[2] == -22 && (int32_t)event.resize.data[3] == -333);
            requested = true;
        }
        if (requested && event.kind == RuneLinuxSyncConfigure && event.windowID == rune_linux_id(target)) {
            paired = true;
        }
        rune_linux_free(event.text);
    }
    assert(paired);
    assert(XSyncQueryCounter(display, counter, &value) && XSyncValueIsZero(value));
    assert(rune_linux_make_current(target));
    glClear(GL_COLOR_BUFFER_BIT);
    assert(rune_linux_present(target));
    rune_linux_resize_ack(target, -333, (uint32_t)-22);
    assert(XSyncQueryCounter(display, counter, &value));
    assert(XSyncValueHigh32(value) == -333 && XSyncValueLow32(value) == (uint32_t)-22);
    rune_linux_close(first);
    rune_linux_close(target);
    rune_linux_group_end();
    puts("X11 paired resize acknowledged after swap");
    return 0;
}

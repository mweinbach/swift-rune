// SPDX-License-Identifier: MIT
// Run only on a private Xvfb or Weston display.
#include "CRuneLinux.h"
#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { uint32_t crtc, output, global, seen; } Capture;

static void visit(void *context, const RuneLinuxDisplay *display) {
    Capture *c = context;
    assert(display->name && display->width && display->height && display->scale > 0);
    ++c->seen;
    if (!display->primary) return;
    c->crtc = display->crtc;
    if (display->output_count > 0) c->output = display->outputs[0];
    c->global = display->wayland_global;
    if (c->global) {
        assert(display->has_geometry && display->mode_width > 0 && display->mode_height > 0);
        assert(display->integer_scale > 0);
        assert(display->has_logical_position && display->logical_width > 0 && display->logical_height > 0);
    }
}

static void check_areas(void) {
    Display *d = XOpenDisplay(NULL);
    assert(d);
    Window root = DefaultRootWindow(d);
    Atom current = XInternAtom(d, "_NET_CURRENT_DESKTOP", False);
    Atom work = XInternAtom(d, "_NET_WORKAREA", False);
    unsigned long index = 1, areas[] = {48, 0, 752, 600, 0, 36, 800, 564};
    XChangeProperty(d, root, current, XA_CARDINAL, 32, PropModeReplace, (unsigned char *)&index, 1);
    XChangeProperty(d, root, work, XA_CARDINAL, 32, PropModeReplace, (unsigned char *)areas, 8);
    XSync(d, False);
    uint32_t xywh[4];
    assert(rune_linux_x11_work_area(xywh));
    assert(xywh[0] == 0 && xywh[1] == 36 && xywh[2] == 800 && xywh[3] == 564);
    index = 99;
    XChangeProperty(d, root, current, XA_CARDINAL, 32, PropModeReplace, (unsigned char *)&index, 1);
    XSync(d, False);
    assert(rune_linux_x11_work_area(xywh));
    assert(xywh[0] == 48 && xywh[1] == 0 && xywh[2] == 752 && xywh[3] == 600);
    XChangeProperty(d, root, work, XA_CARDINAL, 32, PropModeReplace, (unsigned char *)areas, 3);
    XSync(d, False);
    assert(!rune_linux_x11_work_area(xywh));
    XDeleteProperty(d, root, current);
    XDeleteProperty(d, root, work);
    XSync(d, False);
    assert(!rune_linux_x11_work_area(xywh));
    XCloseDisplay(d);
}

int main(void) {
    if (!getenv("RUNE_TEST_PRIVATE_DISPLAY") || strcmp("1", getenv("RUNE_TEST_PRIVATE_DISPLAY"))) return 77;
    Capture first = {0}, next = {0};
    assert(rune_linux_native_displays(&first, visit) > 0);
    assert(rune_linux_native_displays(&next, visit) > 0);
    assert(first.seen && first.seen == next.seen);
    assert(first.crtc == next.crtc && first.output == next.output && first.global == next.global);
    if (!strcmp(getenv("SDL_VIDEODRIVER"), "x11")) {
        assert(first.crtc && first.output && !first.global);
        check_areas();
    } else {
        assert(first.global && !first.crtc && !first.output);
    }
    printf("Monitor identities stable: %u displays, CRTC %u, output %u, wl_output %u\n",
           first.seen, first.crtc, first.output, first.global);
    return 0;
}

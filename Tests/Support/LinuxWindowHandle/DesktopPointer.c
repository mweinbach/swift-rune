#define _POSIX_C_SOURCE 200809L
#include "CRuneLinux.h"
#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <X11/extensions/XTest.h>
#include <assert.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

struct Samples {
    _Atomic unsigned mask;
    _Atomic int x, y;
    _Atomic int edges;
};

static void sample(void *p, int32_t x, int32_t y, int kind, uint32_t detail) {
    struct Samples *s = p;
    if (kind != 0 && detail != 1) return;
    atomic_store(&s->x, x);
    atomic_store(&s->y, y);
    if (kind != 0) {
        int edges = atomic_fetch_add(&s->edges, 1);
        assert(kind == edges + 1);
        assert(x == 114 && y == 129);
    }
    atomic_fetch_or(&s->mask, 1u << kind);
}

static void await(struct Samples *s, unsigned mask) {
    struct timespec delay = {0, 1000000};
    for (int i = 0; i < 2000 && atomic_load(&s->mask) != mask; i++) nanosleep(&delay, NULL);
    assert(atomic_load(&s->mask) == mask);
}

int main(int argc, char **argv) {
    if (!getenv("RUNE_TEST_PRIVATE_DISPLAY") || strcmp(getenv("RUNE_TEST_PRIVATE_DISPLAY"), "1")) return 77;
    if (argc == 2 && !strcmp(argv[1], "--disconnect")) {
        // No Xlib connections in this process. Only the reader is exposed
        // to the private server disappearing before its owner unsubscribes.
        struct Samples samples = {0};
        RuneDesktopMouseWatch *watch = rune_linux_observe_desktop_pointer(&samples, sample);
        assert(watch);
        puts("observing");
        fflush(stdout);
        assert(getchar() == '\n');
        rune_linux_unobserve_desktop_pointer(watch);
        puts("stopped");
        return 0;
    }
    assert(XInitThreads());
    Display *d = XOpenDisplay(NULL);
    assert(d);
    Window window = XCreateSimpleWindow(d, DefaultRootWindow(d), 10, 10, 200, 200, 0, 0, 0);
    XSelectInput(d, window, ButtonPressMask | ButtonReleaseMask | PointerMotionMask);
    XMapWindow(d, window);
    XSync(d, False);
    assert(rune_linux_query_minimized(0) < 0);
    assert(rune_linux_query_minimized(window) == 0);
    Atom wm = XInternAtom(d, "WM_STATE", False);
    long iconic[] = { 3, 0 };
    XChangeProperty(d, window, wm, wm, 32, PropModeReplace, (unsigned char *)iconic, 2);
    XSync(d, False);
    assert(rune_linux_query_minimized(window) == 1);
    XDeleteProperty(d, window, wm);
    Atom net = XInternAtom(d, "_NET_WM_STATE", False);
    Atom hidden = XInternAtom(d, "_NET_WM_STATE_HIDDEN", False);
    XChangeProperty(d, window, net, XA_ATOM, 32, PropModeReplace, (unsigned char *)&hidden, 1);
    XSync(d, False);
    assert(rune_linux_query_minimized(window) == 1);
    XDeleteProperty(d, window, net);
    XSync(d, False);
    assert(rune_linux_query_minimized(window) == 0);

    struct Samples samples = {0};
    RuneDesktopMouseWatch *watch = rune_linux_observe_desktop_pointer(&samples, sample);
    assert(watch);
    assert(XTestFakeMotionEvent(d, -1, 114, 129, 0));
    XSync(d, False);
    await(&samples, 1);
    assert(atomic_load(&samples.x) == 114 && atomic_load(&samples.y) == 129);
    assert(XTestFakeButtonEvent(d, 1, True, 0));
    assert(XTestFakeButtonEvent(d, 1, False, 0));
    XSync(d, False);
    await(&samples, 7);
    rune_linux_unobserve_desktop_pointer(watch);
    XEvent event;
    assert(XCheckWindowEvent(d, window, PointerMotionMask, &event));
    assert(XCheckWindowEvent(d, window, ButtonPressMask, &event));
    assert(XCheckWindowEvent(d, window, ButtonReleaseMask, &event));
    assert(XTestFakeMotionEvent(d, -1, 10, 9, 0));
    XDestroyWindow(d, window);
    XSync(d, False);
    assert(rune_linux_query_minimized(window) < 0);
    assert(atomic_load(&samples.x) == 114 && atomic_load(&samples.y) == 129);

    // While this client grabs the private test display it can still send
    // motion, but Xvfb cannot respond to the reader's QueryPointer. Stopping
    // the reader must finish without waiting for a server response.
    alarm(15);
    for (int i = 0; i < 4; ++i) {
        struct Samples burst = {0};
        watch = rune_linux_observe_desktop_pointer(&burst, sample);
        assert(watch);
        XGrabServer(d);
        assert(XTestFakeMotionEvent(d, -1, 100 + i, 80, 0));
        XSync(d, False);
        rune_linux_unobserve_desktop_pointer(watch);
        XUngrabServer(d);
        XSync(d, False);
    }
    alarm(0);
    XCloseDisplay(d);
    puts("X11 desktop pointer and minimized-state probe passed");
    return 0;
}

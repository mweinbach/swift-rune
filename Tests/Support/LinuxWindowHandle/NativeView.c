#define _POSIX_C_SOURCE 200809L
#include "CRuneLinux.h"
#include <X11/Xlib.h>
#include <X11/extensions/shape.h>
#include <wayland-client.h>
#include <assert.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <stdatomic.h>
#include <time.h>

static atomic_int wakes;
void rune_linux_wake(uint32_t window, uint32_t type) {
    assert(window == 0 && type == 42);
    atomic_fetch_add(&wakes, 1);
}

static Window parent_of(Display *d, Window w) {
    Window root = 0, parent = 0, *children = NULL;
    unsigned count;
    assert(XQueryTree(d, w, &root, &parent, &children, &count));
    if (children) XFree(children);
    return parent;
}

static void poll_views(void) {
    struct timespec tick = {0, 1000000};
    for (int n = 0; n < 25; ++n) {
        rune_linux_views_pump();
        nanosleep(&tick, NULL);
    }
}

static void x11(void) {
    Display *d = XOpenDisplay(NULL);
    assert(d);
    Window first = XCreateSimpleWindow(d, DefaultRootWindow(d), 10, 10, 300, 300, 0, 0, 0);
    Window second = XCreateSimpleWindow(d, DefaultRootWindow(d), 340, 10, 300, 300, 0, 0, 0);
    XMapWindow(d, first);
    XMapWindow(d, second);
    XSync(d, False);
    RuneLinuxNativeHandles one = {.display = d, .xid = first};
    RuneLinuxNativeHandles two = {.display = d, .xid = second};
    RuneLinuxNativeHandles raw, other;
    RuneLinuxView *a = rune_linux_view_create(&one, 42);
    RuneLinuxView *b = rune_linux_view_create(&two, 42);
    assert(a && b && rune_linux_view_shape(a) == 3);
    assert(rune_linux_view_handles(a, &raw) && raw.xid && raw.display == d);
    assert(rune_linux_view_handles(b, &other) && other.xid && other.display == d);
    assert(raw.xid != other.xid);
    RuneLinuxViewRect clip = {40,30,180,90}, inner = {-10,-5,200,100};
    RuneLinuxViewBand cut[] = {{0,0,100,90}, {120,0,60,90}};
    assert(rune_linux_view_apply(a, clip, inner, cut, 2, NULL, -1, true, RuneViewAllChanges));
    assert(rune_linux_view_apply(b, clip, inner, NULL, -1, NULL, -1, true, RuneViewAllChanges));
    rune_linux_view_commit(&one);
    poll_views();
    Window outer = parent_of(d, raw.xid);
    assert(parent_of(d, outer) == first);
    XWindowAttributes attr;
    assert(XGetWindowAttributes(d, raw.xid, &attr) && attr.map_state == IsViewable);
    assert(attr.x == -10 && attr.y == -5 && attr.width == 200 && attr.height == 100);
    int count, order;
    XRectangle *rects = XShapeGetRectangles(d, outer, ShapeBounding, &count, &order);
    assert(count == 2 && rects[0].width == 100 && rects[1].x == 120);
    XFree(rects);
    Window child = XCreateSimpleWindow(d, raw.xid, 1, 1, 2, 2, 0, 0, 0);
    Window sibling = XCreateSimpleWindow(d, other.xid, 1, 1, 2, 2, 0, 0, 0);
    XMapWindow(d, child);
    XMapWindow(d, sibling);
    XSync(d, False);
    poll_views();
    assert(atomic_load(&wakes) > 0);
    assert(rune_linux_view_take_events(a) & RuneViewChildrenChanged);
    assert(rune_linux_view_take_events(b) & RuneViewChildrenChanged);
    assert(rune_linux_view_has_children(a) && rune_linux_view_has_children(b));
    assert(XGetWindowAttributes(d, child, &attr) && attr.width == 200 && attr.height == 100);
    assert(XGetWindowAttributes(d, sibling, &attr) && attr.width == 200 && attr.height == 100);
    // A toolkit can move or discard a newly created widget before the host
    // pumps its pending CreateNotify and MapNotify events.
    Window moved = XCreateSimpleWindow(d, raw.xid, 1, 1, 10, 15, 0, 0, 0);
    XMapWindow(d, moved);
    XReparentWindow(d, moved, first, 111, 133);
    XResizeWindow(d, moved, 57, 41);
    XSync(d, False);
    poll_views();
    assert(XGetWindowAttributes(d, moved, &attr));
    assert(attr.x == 111 && attr.y == 133 && attr.width == 57 && attr.height == 41);
    XDestroyWindow(d, moved);
    assert(rune_linux_view_enter(a, false, false) && rune_linux_view_focused(a));
    assert(rune_linux_view_apply(a, clip, inner, cut, 2, NULL, -1, false, RuneViewChangeInput));
    rune_linux_view_commit(&one);
    assert(!rune_linux_view_focused(a));
    rects = XShapeGetRectangles(d, outer, ShapeInput, &count, &order);
    assert(!count);
    XFree(rects);
    assert(!rune_linux_view_enter(a, false, true));
    rune_linux_view_hide(a);
    assert(rune_linux_view_handles(a, &raw));
    assert(rune_linux_view_reparent(a, &two));
    assert(rune_linux_view_apply(a, clip, inner, NULL, -1, NULL, -1, true, RuneViewAllChanges));
    RuneLinuxView *stack[] = {a, b};
    rune_linux_view_stack(stack, 2);
    rune_linux_view_commit(&two);
    poll_views();
    assert(parent_of(d, outer) == second && parent_of(d, child) == raw.xid);
    assert(XGetWindowAttributes(d, child, &attr) && attr.map_state == IsViewable);
    Window r, p, *children;
    unsigned size;
    assert(XQueryTree(d, second, &r, &p, &children, &size));
    assert(size == 2 && children[0] == outer && children[1] == parent_of(d, other.xid));
    XFree(children);
    XDestroyWindow(d, child);
    XSync(d, False);
    assert(!rune_linux_view_has_children(a) && !rune_linux_view_enter(a, false, false));
    assert(rune_linux_view_enter(a, false, true));
    XDestroyWindow(d, second);
    XSync(d, False);
    poll_views();
    assert(!rune_linux_view_handles(a, &raw) && !rune_linux_view_handles(b, &raw));
    rune_linux_view_destroy(a);
    rune_linux_view_destroy(b);
    rune_linux_views_display_closing();
    XDestroyWindow(d, first);
    XCloseDisplay(d);
    puts("X11 NativeView probe passed");
}

static struct wl_compositor *compositor;
static void global(void *p, struct wl_registry *registry, uint32_t id, const char *name, uint32_t version) {
    (void)p; (void)version;
    if (strcmp(name, "wl_compositor") == 0)
        compositor = wl_registry_bind(registry, id, &wl_compositor_interface, 1);
}
static void gone(void *p, struct wl_registry *registry, uint32_t id) {
    (void)p; (void)registry; (void)id;
}

static void wayland(void) {
    struct wl_display *d = wl_display_connect(NULL);
    assert(d);
    struct wl_registry *registry = wl_display_get_registry(d);
    const struct wl_registry_listener listener = {global, gone};
    assert(wl_registry_add_listener(registry, &listener, NULL) == 0);
    assert(wl_display_roundtrip(d) >= 0 && compositor);
    RuneLinuxNativeHandles parent = {.display = d, .surface = wl_compositor_create_surface(compositor)};
    RuneLinuxNativeHandles raw;
    RuneLinuxView *a = rune_linux_view_create(&parent, 1);
    RuneLinuxView *b = rune_linux_view_create(&parent, 1);
    assert(a && b && rune_linux_view_handles(a, &raw));
    assert(raw.display == d && raw.surface && !raw.xid);
    void *surface = raw.surface;
    RuneLinuxViewRect rect = {7,3,56,55};
    assert(rune_linux_view_apply(a, rect, rect, NULL, -1, NULL, -1, false, RuneViewAllChanges));
    assert(rune_linux_view_apply(b, rect, rect, NULL, -1, NULL, -1, true, RuneViewAllChanges));
    RuneLinuxView *order[] = {a, b};
    rune_linux_view_stack(order, 2);
    rune_linux_view_commit(&parent);
    assert(wl_display_roundtrip(d) >= 0 && !rune_linux_view_enter(a, false, true));
    rune_linux_view_hide(a);
    rune_linux_view_commit(&parent);
    assert(wl_display_roundtrip(d) >= 0);
    assert(rune_linux_view_handles(a, &raw) && surface == raw.surface);
    assert(rune_linux_view_apply(a, rect, rect, NULL, -1, NULL, -1, true, RuneViewAllChanges));
    rune_linux_view_commit(&parent);
    assert(wl_display_roundtrip(d) >= 0);
    rune_linux_view_hide(a);
    rune_linux_view_destroy(b);
    wl_surface_destroy(parent.surface);
    assert(wl_display_roundtrip(d) >= 0);
    rune_linux_views_display_closing();
    assert(!rune_linux_view_handles(a, &raw));
    wl_registry_destroy(registry);
    wl_compositor_destroy(compositor);
    wl_display_disconnect(d);
    rune_linux_view_destroy(a);
    puts("Wayland NativeView probe passed");
}

int main(void) {
    if (!getenv("RUNE_TEST_PRIVATE_DISPLAY") || strcmp(getenv("RUNE_TEST_PRIVATE_DISPLAY"), "1")) return 77;
    if (getenv("SDL_VIDEODRIVER") && !strcmp(getenv("SDL_VIDEODRIVER"), "wayland")) wayland(); else x11();
    return 0;
}

#if defined(__linux__) && !defined(__ANDROID__)
#define _POSIX_C_SOURCE 200809L
#include "CRuneLinux.h"
#include "WaylandSync.h"
#include <X11/Xmd.h>
#include <X11/extensions/shapeproto.h>
#include <xcb/xcb.h>
#include <xcb/xcbext.h>
#include <pthread.h>
#include <stdlib.h>
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>
#include <sys/eventfd.h>
#include <sys/uio.h>
#include <unistd.h>

struct RuneLinuxView {
    RuneLinuxNativeHandles parent;
    struct RuneLinuxView *next;
    bool alive, mapped, hit, new_children;
    int events;
    xcb_window_t clip, inner;
    uint32_t width, height;
    struct wl_surface *surface;
    uint64_t display_generation;
    struct wl_subsurface *role;
};

// One connection and event router for the whole SDL loop. Never take an
// X11 child event out of SDL's queue or lose a sibling window's events.
static RuneLinuxView *views;
static struct {
    xcb_connection_t *conn;
    int users;
    uint8_t shape;
    uint32_t wake;
    pthread_t thread;
    int pipe, fd;
    atomic_bool signalled, stopped;
} xviews;

static void signal_reader(void) {
    uint64_t one = 1;
    while (write(xviews.pipe, &one, sizeof one) < 0 && errno == EINTR) {}
}

// Only the UI thread touches XCB. The reader signals readiness, then
// sleeps until the entire batch has been routed by the UI thread.
static void *watch_x_views(void *unused) {
    (void)unused;
    while (!atomic_load(&xviews.stopped)) {
        struct pollfd fds[2] = {
            {.fd = xviews.pipe, .events = POLLIN},
            {.fd = atomic_load(&xviews.signalled) ? -1 : xviews.fd, .events = POLLIN}
        };
        int result = poll(fds, 2, -1);
        if (result < 0 && errno == EINTR) continue;
        if (result < 0 || atomic_load(&xviews.stopped)) break;
        if (fds[0].revents & POLLIN) {
            uint64_t tokens;
            while (read(xviews.pipe, &tokens, sizeof tokens) < 0 && errno == EINTR) {}
        }
        if (fds[1].revents) {
            atomic_store(&xviews.signalled, true);
            rune_linux_wake(0, xviews.wake);
            if (fds[1].revents & (POLLERR | POLLNVAL | POLLHUP)) break;
        }
    }
    return NULL;
}

// SHAPE requests use the public protocol structures and xcb_send_request.
// No extra runtime library or process-wide Xlib error handler is needed.
static xcb_extension_t shape_extension = { "SHAPE", 0 };

static unsigned send_shape(uint8_t opcode, void *data, size_t length,
                           const RuneLinuxViewBand *rectangles, int count) {
    _Static_assert(sizeof(RuneLinuxViewBand) == 8, "SHAPE rectangle wire layout");
    const xcb_protocol_request_t request = {
        count ? 2u : 1u, &shape_extension, opcode, opcode != X_ShapeQueryVersion
    };
    struct iovec parts[4] = {{0}, {0}, {data, length}, {(void *)rectangles, (size_t)count * 8}};
    return xcb_send_request(xviews.conn, opcode ? 0 : XCB_REQUEST_CHECKED, parts + 2, &request);
}

static uint8_t query_shape(void) {
    const xcb_query_extension_reply_t *ext = xcb_get_extension_data(xviews.conn, &shape_extension);
    if (!ext || !ext->present) return 0;
    xShapeQueryVersionReq req = {0};
    const unsigned seq = send_shape(X_ShapeQueryVersion, &req, sizeof req, NULL, 0);
    xShapeQueryVersionReply *reply = xcb_wait_for_reply(xviews.conn, seq, NULL);
    if (!reply) return 0;
    const uint8_t flags = reply->majorVersion > 1 ? 3 : reply->majorVersion < 1 ? 0 :
                          reply->minorVersion >= 1 ? 3 : 1;
    free(reply);
    return flags;
}

static void set_shape(xcb_window_t target, uint8_t kind, const RuneLinuxViewBand *rects, int count) {
    if (count < 0) {
        xShapeMaskReq req = {.op = ShapeSet, .destKind = kind, .dest = target, .src = XCB_NONE};
        send_shape(X_ShapeMask, &req, sizeof req, NULL, 0);
        return;
    }
    xShapeRectanglesReq req = {.op = ShapeSet, .destKind = kind,
                                .ordering = XCB_CLIP_ORDERING_UNSORTED, .dest = target};
    send_shape(X_ShapeRectangles, &req, sizeof req, rects, count);
}

static bool x_views_start(uint32_t wake) {
    if (xviews.conn) return !xcb_connection_has_error(xviews.conn);
    xviews.conn = xcb_connect(NULL, NULL);
    if (!xviews.conn || xcb_connection_has_error(xviews.conn)) goto fail;
    xviews.shape = query_shape();
    xviews.fd = xcb_get_file_descriptor(xviews.conn);
    xviews.wake = wake;
    xviews.pipe = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
    if (xviews.pipe < 0) goto fail;
    atomic_init(&xviews.stopped, false);
    atomic_init(&xviews.signalled, false);
    if (!pthread_create(&xviews.thread, NULL, watch_x_views, NULL)) return true;
    close(xviews.pipe);
fail:
    if (xviews.conn) xcb_disconnect(xviews.conn);
    xviews.conn = NULL;
    return false;
}

static void x_views_end(void) {
    if (xviews.users || !xviews.conn) return;
    atomic_store(&xviews.stopped, true);
    signal_reader();
    pthread_join(xviews.thread, NULL);
    close(xviews.pipe);
    xcb_disconnect(xviews.conn);
    xviews.conn = NULL;
}

static bool success(xcb_void_cookie_t cookie) {
    xcb_generic_error_t *error = xcb_request_check(xviews.conn, cookie);
    if (!error) return !xcb_connection_has_error(xviews.conn);
    free(error);
    return false;
}

static xcb_window_t create_child(xcb_window_t parent, uint32_t mask) {
    const xcb_window_t id = xcb_generate_id(xviews.conn);
    uint32_t values[] = {1, mask};
    if (!success(xcb_create_window_checked(xviews.conn, XCB_COPY_FROM_PARENT, id, parent,
            0, 0, 1, 1, 0, XCB_WINDOW_CLASS_INPUT_OUTPUT, XCB_COPY_FROM_PARENT,
            XCB_CW_OVERRIDE_REDIRECT | XCB_CW_EVENT_MASK, values))) return XCB_NONE;
    return id;
}

static bool create_x_view(RuneLinuxView *view, uint32_t wake) {
    if (!x_views_start(wake)) return false;
    const uint32_t mask = XCB_EVENT_MASK_STRUCTURE_NOTIFY | XCB_EVENT_MASK_FOCUS_CHANGE;
    view->clip = create_child((xcb_window_t)view->parent.xid, mask);
    if (view->clip) {
        view->inner = create_child(view->clip, mask | XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY);
        if (view->inner) {
            xviews.users++;
            return true;
        }
        xcb_destroy_window(xviews.conn, view->clip);
    }
    x_views_end();
    return false;
}

static xcb_query_tree_reply_t *query_tree(xcb_window_t id) {
    return xcb_query_tree_reply(xviews.conn, xcb_query_tree(xviews.conn, id), NULL);
}

static void resize_child(RuneLinuxView *view, xcb_window_t child) {
    if (!view->width || !view->height) return;
    const uint32_t values[] = {0, 0, view->width, view->height};
    xcb_configure_window(xviews.conn, child, XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y |
                         XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT, values);
}

static void resize_children(RuneLinuxView *view) {
    xcb_query_tree_reply_t *tree = query_tree(view->inner);
    if (!tree) return;
    const xcb_window_t *children = xcb_query_tree_children(tree);
    for (int i = 0; i < tree->children_len; ++i) resize_child(view, children[i]);
    free(tree);
}

static int32_t position(int32_t position) {
    return position < INT16_MIN ? INT16_MIN : position > INT16_MAX ? INT16_MAX : position;
}
static uint32_t extent(int32_t n) { return n < 1 ? 1u : n > UINT16_MAX ? UINT16_MAX : (uint32_t)n; }

static void configure(xcb_window_t id, RuneLinuxViewRect rect) {
    uint32_t values[] = {(uint32_t)position(rect.x), (uint32_t)position(rect.y), extent(rect.width), extent(rect.height)};
    xcb_configure_window(xviews.conn, id, XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y |
                         XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT, values);
}

static void route_x_event(xcb_generic_event_t *event) {
    uint8_t type = event->response_type & 0x7f;
    if (!type) return;
    for (RuneLinuxView *view = views; view; view = view->next) {
        if (!view->alive || !view->inner) continue;
        xcb_window_t parent = 0, child = 0;
        switch (type) {
        case XCB_CREATE_NOTIFY: {
            xcb_create_notify_event_t *create = (void *)event;
            parent = create->parent;
            child = create->window;
            break;
        }
        case XCB_REPARENT_NOTIFY: {
            xcb_reparent_notify_event_t *move = (void *)event;
            if (move->event == view->inner) view->events |= RuneViewChildrenChanged;
            parent = move->parent;
            child = move->window;
            break;
        }
        case XCB_MAP_NOTIFY: {
            xcb_map_notify_event_t *map = (void *)event;
            parent = map->event;
            child = map->window;
            break;
        }
        case XCB_DESTROY_NOTIFY: {
            xcb_destroy_notify_event_t *destroy = (void *)event;
            if (destroy->window == view->clip || destroy->window == view->inner) {
                view->events |= RuneViewInvalid;
                view->alive = false;
            } else if (destroy->event == view->inner) {
                view->events |= RuneViewChildrenChanged;
            }
            break;
        }
        case XCB_FOCUS_IN:
        case XCB_FOCUS_OUT: {
            xcb_focus_in_event_t *focus = (void *)event;
            if (focus->event == view->clip || focus->event == view->inner)
                view->events |= RuneViewFocusChanged;
            break;
        }
        }
        if (parent == view->inner && child != view->inner) {
            view->new_children = true;
            view->events |= RuneViewChildrenChanged;
        }
    }
}

void rune_linux_views_pump(void) {
    if (!xviews.conn) return;
    xcb_generic_event_t *event;
    while ((event = xcb_poll_for_event(xviews.conn))) {
        route_x_event(event);
        free(event);
    }
    if (xcb_connection_has_error(xviews.conn)) {
        for (RuneLinuxView *view = views; view; view = view->next)
            if (view->inner) view->alive = false;
    }
    // A widget can leave its container before its CreateNotify, MapNotify
    // or ReparentNotify is read. Resize only the children still present,
    // reconciling the whole burst with one QueryTree per affected slot.
    for (RuneLinuxView *view = views; view; view = view->next) {
        if (!view->alive || !view->new_children) continue;
        view->new_children = false;
        resize_children(view);
    }
    // A synchronous reply can move another event from the socket into
    // XCB's queue, beyond the reach of the descriptor readiness watcher.
    if ((event = xcb_poll_for_queued_event(xviews.conn))) {
        route_x_event(event);
        free(event);
        rune_linux_wake(0, xviews.wake);
    }
    xcb_flush(xviews.conn);
    if (atomic_exchange(&xviews.signalled, false)) signal_reader();
}

int rune_linux_view_take_events(RuneLinuxView *view) {
    if (!view || !view->alive) return RuneViewInvalid;
    int events = view->events;
    view->events = 0;
    return events;
}

bool rune_linux_view_has_children(RuneLinuxView *view) {
    if (!view || !view->alive || !view->inner) return false;
    xcb_query_tree_reply_t *tree = query_tree(view->inner);
    const bool occupied = tree && tree->children_len;
    free(tree);
    return occupied;
}

bool rune_linux_view_focused(RuneLinuxView *view) {
    if (!view || !view->alive || !view->inner) return false;
    xcb_get_input_focus_reply_t *focus = xcb_get_input_focus_reply(xviews.conn, xcb_get_input_focus(xviews.conn), NULL);
    if (!focus) return false;
    xcb_window_t id = focus->focus;
    free(focus);
    for (int i = 0; i < 64 && id > XCB_INPUT_FOCUS_POINTER_ROOT && id != view->parent.xid; ++i) {
        if (id == view->inner || id == view->clip) return true;
        xcb_query_tree_reply_t *tree = query_tree(id);
        if (!tree) return false;
        id = tree->parent;
        free(tree);
    }
    return false;
}

void rune_linux_view_reclaim(RuneLinuxView *view) {
    if (!rune_linux_view_focused(view)) return;
    xcb_set_input_focus(xviews.conn, XCB_INPUT_FOCUS_PARENT, (xcb_window_t)view->parent.xid, XCB_CURRENT_TIME);
    xcb_flush(xviews.conn);
}

bool rune_linux_view_enter(RuneLinuxView *view, bool backwards, bool occupied) {
    if (!view || !view->alive || !view->inner || !view->mapped || !view->hit) return false;
    xcb_query_tree_reply_t *tree = query_tree(view->inner);
    if (!tree) return false;
    xcb_window_t target = occupied ? view->inner : XCB_NONE;
    if (tree->children_len) target = xcb_query_tree_children(tree)[backwards ? tree->children_len - 1 : 0];
    free(tree);
    return target && success(xcb_set_input_focus_checked(xviews.conn, XCB_INPUT_FOCUS_PARENT,
                                                          target, XCB_CURRENT_TIME));
}

// The window and its subsurfaces all belong to SDL's Wayland connection.
// Discover only the two globals needed here on a private, bounded queue.
// SDL remains the owner of the display and the parent surface.
static struct {
    struct wl_display *display;
    uint64_t generation;
    struct wl_compositor *compositor;
    struct wl_subcompositor *subcompositor;
} wayland;

static void discover(void *user, struct wl_registry *registry, uint32_t name,
                     const char *interface, uint32_t version) {
    (void)user;
    if (!version) return;
    if (!wayland.compositor && !strcmp(interface, wl_compositor_interface.name)) {
        wayland.compositor = wl_registry_bind(registry, name, &wl_compositor_interface,
                                              version < 4 ? version : 4);
        if (wayland.compositor) wl_proxy_set_queue((struct wl_proxy *)wayland.compositor, NULL);
    } else if (!wayland.subcompositor && !strcmp(interface, wl_subcompositor_interface.name)) {
        wayland.subcompositor = wl_registry_bind(registry, name, &wl_subcompositor_interface, 1);
        if (wayland.subcompositor) wl_proxy_set_queue((struct wl_proxy *)wayland.subcompositor, NULL);
    }
}

static void removed(void *user, struct wl_registry *registry, uint32_t name) {
    (void)user; (void)registry; (void)name;
}

static bool live_view(const RuneLinuxView *view) {
    return rune_linux_wayland_display_matches(view->parent.display, view->display_generation);
}

static bool wayland_start(struct wl_display *display) {
    if (!display || wl_display_get_error(display)) return false;
    if (wayland.display && !rune_linux_wayland_display_matches(wayland.display, wayland.generation))
        memset(&wayland, 0, sizeof wayland);
    if (wayland.display) return wayland.display == display;
    uint64_t generation = rune_linux_wayland_bind_display(display);
    if (!generation) return false;
    struct wl_event_queue *queue = wl_display_create_queue(display);
    if (!queue) return false;
    struct wl_display *wrapper = wl_proxy_create_wrapper(display);
    if (!wrapper) { wl_event_queue_destroy(queue); return false; }
    wl_proxy_set_queue((struct wl_proxy *)wrapper, queue);
    struct wl_registry *registry = wl_display_get_registry(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    static const struct wl_registry_listener listener = {discover, removed};
    bool ok = registry && !wl_registry_add_listener(registry, &listener, NULL) &&
        rune_wayland_sync_queue(display, queue, rune_sync_now_ms() + RuneWaylandSyncTimeoutMs) == RuneSyncDone &&
        wayland.compositor && wayland.subcompositor;
    if (registry) wl_registry_destroy(registry);
    wl_event_queue_destroy(queue);
    if (ok) {
        wayland.display = display;
        wayland.generation = generation;
        return true;
    }
    if (wayland.compositor) wl_compositor_destroy(wayland.compositor);
    if (wayland.subcompositor) wl_subcompositor_destroy(wayland.subcompositor);
    memset(&wayland, 0, sizeof wayland);
    return false;
}

static void surface_output(void *context, struct wl_surface *surface, struct wl_output *output) {
    (void)context; (void)surface; (void)output;
}

static bool wayland_input(RuneLinuxView *view, bool hit) {
    struct wl_region *empty = hit ? NULL : wl_compositor_create_region(wayland.compositor);
    if (!hit && !empty) return false;
    wl_surface_set_input_region(view->surface, empty);
    wl_surface_commit(view->surface);
    if (empty) wl_region_destroy(empty);
    return true;
}

static void close_wayland(RuneLinuxView *view) {
    if (live_view(view)) {
        if (view->role) wl_subsurface_destroy(view->role);
        if (view->surface) wl_surface_destroy(view->surface);
    }
    view->role = NULL;
    view->surface = NULL;
    view->alive = false;
}

RuneLinuxView *rune_linux_view_create(const RuneLinuxNativeHandles *parent, uint32_t wake_type) {
    if (!parent || !parent->display || (!parent->xid && !parent->surface)) return NULL;
    RuneLinuxView *view = calloc(1, sizeof *view);
    if (!view) return NULL;
    view->parent = *parent;
    if (parent->surface) {
        if (!wayland_start(parent->display)) goto fail;
        view->display_generation = wayland.generation;
        view->surface = wl_compositor_create_surface(wayland.compositor);
        if (!view->surface) goto fail;
        static const struct wl_surface_listener listener = {.enter = surface_output, .leave = surface_output};
        // The first visible frame enables input. An unattached slot must
        // already exclude input even when the first draw is occluded.
        if (wl_surface_add_listener(view->surface, &listener, NULL) || !wayland_input(view, false)) {
            close_wayland(view);
            goto fail;
        }
        wl_display_flush(wayland.display);
    } else if (!create_x_view(view, wake_type)) goto fail;
    view->alive = true;
    view->next = views;
    views = view;
    return view;
fail:
    free(view);
    return NULL;
}

bool rune_linux_view_handles(RuneLinuxView *view, RuneLinuxNativeHandles *out) {
    if (!view || !view->alive || !out) return false;
    if (view->surface && (!live_view(view) || wl_display_get_error(wayland.display))) return false;
    if (view->inner && xcb_connection_has_error(xviews.conn)) return false;
    *out = view->parent;
    out->xid = view->inner;
    out->surface = view->surface;
    return true;
}

uint8_t rune_linux_view_shape(RuneLinuxView *view) {
    return view && view->alive && view->inner ? xviews.shape : 0;
}

bool rune_linux_view_reparent(RuneLinuxView *view, const RuneLinuxNativeHandles *parent) {
    if (!view || !view->alive || !parent || !parent->xid || !view->inner) return false;
    if (view->parent.xid == parent->xid) return true;
    rune_linux_view_hide(view);
    if (!success(xcb_reparent_window_checked(xviews.conn, view->clip, (xcb_window_t)parent->xid, 0, 0))) return false;
    view->parent = *parent;
    return true;
}

bool rune_linux_view_apply(RuneLinuxView *view, RuneLinuxViewRect clip, RuneLinuxViewRect inner,
                           const RuneLinuxViewBand *clip_mask, int clip_count,
                           const RuneLinuxViewBand *inner_mask, int inner_count, bool hit, int changes) {
    if (!view || !view->alive || clip.width <= 0 || clip.height <= 0 ||
        inner.width <= 0 || inner.height <= 0) return false;
    if (!view->mapped) changes = RuneViewAllChanges;
    if (view->surface) {
        if (!live_view(view)) return false;
        if (!view->role) {
            view->role = wl_subcompositor_get_subsurface(wayland.subcompositor, view->surface, view->parent.surface);
            if (!view->role) return false;
            wl_subsurface_set_sync(view->role);
        }
        if (changes & RuneViewChangeClip) wl_subsurface_set_position(view->role, clip.x, clip.y);
        if ((changes & RuneViewChangeInput) && !wayland_input(view, hit)) return false;
    } else {
        if (!hit && !(xviews.shape & 2)) return false;
        if (view->hit && !hit) rune_linux_view_reclaim(view);
        if (changes & RuneViewChangeClip) configure(view->clip, clip);
        if (changes & RuneViewChangeInner) {
            configure(view->inner, inner);
            if (view->width != extent(inner.width) || view->height != extent(inner.height)) {
                view->width = extent(inner.width);
                view->height = extent(inner.height);
                resize_children(view);
            }
        }
        if (xviews.shape & 1) {
            if (changes & RuneViewChangeClipShape) set_shape(view->clip, ShapeBounding, clip_mask, clip_count);
            if (changes & RuneViewChangeInnerShape) set_shape(view->inner, ShapeBounding, inner_mask, inner_count);
        }
        if ((xviews.shape & 2) && (changes & RuneViewChangeInput)) {
            set_shape(view->clip, ShapeInput, NULL, hit ? -1 : 0);
            set_shape(view->inner, ShapeInput, NULL, hit ? -1 : 0);
        }
        if (!view->mapped) {
            xcb_map_window(xviews.conn, view->inner);
            xcb_map_window(xviews.conn, view->clip);
        }
    }
    view->mapped = true;
    view->hit = hit;
    return true;
}

void rune_linux_view_stack(RuneLinuxView *const *order, int count) {
    if (count <= 0 || !order || !order[0]) return;
    RuneLinuxView *first = order[0];
    if (first->surface) {
        struct wl_surface *previous = first->parent.surface;
        for (int i = 0; i < count; ++i) {
            if (!order[i] || !order[i]->role || order[i]->parent.surface != first->parent.surface) continue;
            wl_subsurface_place_above(order[i]->role, previous);
            previous = order[i]->surface;
        }
    } else if (first->inner && count > 1) {
        xcb_query_tree_reply_t *tree = query_tree((xcb_window_t)first->parent.xid);
        if (!tree) return;
        const xcb_window_t *children = xcb_query_tree_children(tree);
        int matched = 0;
        for (int i = 0; i < tree->children_len && matched < count; i++)
            if (order[matched] && children[i] == order[matched]->clip) matched++;
        free(tree);
        if (matched == count) return;
        for (int i = 1; i < count; ++i) {
            if (!order[i] || !order[i - 1]) continue;
            uint32_t values[] = {order[i - 1]->clip, XCB_STACK_MODE_ABOVE};
            xcb_configure_window(xviews.conn, order[i]->clip,
                                 XCB_CONFIG_WINDOW_SIBLING | XCB_CONFIG_WINDOW_STACK_MODE, values);
        }
    }
}

void rune_linux_view_commit(const RuneLinuxNativeHandles *parent) {
    if (!parent) return;
    if (parent->surface && parent->display == wayland.display &&
        rune_linux_wayland_display_matches(wayland.display, wayland.generation)) {
        wl_surface_commit(parent->surface);
        wl_display_flush(wayland.display);
    } else if (xviews.conn) xcb_flush(xviews.conn);
}

void rune_linux_view_hide(RuneLinuxView *view) {
    if (!view || !view->alive || !view->mapped) return;
    if (view->surface) {
        if (!live_view(view)) { close_wayland(view); return; }
        if (view->role) wl_subsurface_destroy(view->role);
        view->role = NULL;
        if (view->hit) wayland_input(view, false);
    } else {
        rune_linux_view_reclaim(view);
        xcb_unmap_window(xviews.conn, view->clip);
        xcb_flush(xviews.conn);
    }
    view->mapped = false;
    view->hit = false;
}

void rune_linux_view_destroy(RuneLinuxView *view) {
    if (!view) return;
    RuneLinuxView **entry = &views;
    while (*entry && *entry != view) entry = &(*entry)->next;
    if (*entry) *entry = view->next;
    if (view->inner) {
        if (view->alive) rune_linux_view_reclaim(view);
        xcb_destroy_window(xviews.conn, view->clip);
        xcb_flush(xviews.conn);
        xviews.users--;
        x_views_end();
    } else {
        close_wayland(view);
    }
    free(view);
}

void rune_linux_views_display_closing(void) {
    // A NativeView may outlive its App. Retired surface handles must never
    // be destroyed against a display that SDL has already disconnected.
    for (RuneLinuxView *view = views; view; view = view->next)
        if (view->surface) close_wayland(view);
    if (rune_linux_wayland_display_matches(wayland.display, wayland.generation)) {
        if (wayland.subcompositor) wl_subcompositor_destroy(wayland.subcompositor);
        if (wayland.compositor) wl_compositor_destroy(wayland.compositor);
        wl_display_flush(wayland.display);
    }
    memset(&wayland, 0, sizeof wayland);
}
#endif

#if defined(__linux__) && !defined(__ANDROID__)
/* The SDL display is borrowed. Registry, roles and input objects all dispatch
 * on a private queue so a synchronous configure cannot reenter SDL or an app. */
#include "LinuxPopupWaylandInternal.h"
#include <errno.h>
#include <math.h>
#include <limits.h>
#include <poll.h>
#include <string.h>
#include <time.h>

/* wayland-scanner private-code for stable/xdg-shell, stable/viewporter and
 * staging/fractional-scale. Keep all interface symbols local to Rune. */
#define xdg_wm_base_interface rune_popup_xdg_wm_base_interface
#define xdg_surface_interface rune_popup_xdg_surface_interface
#define xdg_positioner_interface rune_popup_xdg_positioner_interface
#define xdg_popup_interface rune_popup_xdg_popup_interface
#define xdg_toplevel_interface rune_popup_xdg_toplevel_interface
#define wp_viewporter_interface rune_popup_wp_viewporter_interface
#define wp_viewport_interface rune_popup_wp_viewport_interface
#define wp_fractional_scale_v1_interface rune_popup_wp_fractional_scale_v1_interface
#define wp_fractional_scale_manager_v1_interface rune_popup_wp_fractional_scale_manager_v1_interface
#include "WaylandPopupProtocol.inc"

enum {
    ShellCreatePositioner = 1, ShellSurface = 2, ShellPong = 3,
    PositionerSize = 1, PositionerRect, PositionerAnchor, PositionerGravity,
    PositionerConstraints, PositionerOffset, PositionerReactive, PositionerParentSize, PositionerParentSerial,
    SurfacePopup = 2, SurfaceGeometry = 3, SurfaceAck = 4,
    PopupGrab = 1, PopupReposition = 2,
    GetViewport = 1, ViewportDestination = 2, GetFractionalScale = 1
};

static void release(struct wl_proxy *proxy) {
    if (!proxy) return;
    wl_proxy_marshal(proxy, 0);
    wl_proxy_destroy(proxy);
}

static void drop_proxy(struct PopupWaylandGroup *wl, struct wl_proxy *proxy) {
    if (!proxy) return;
    if (wl->display_dead) wl_proxy_destroy(proxy);
    else release(proxy);
}

static void ping(void *data, struct wl_proxy *shell, uint32_t serial) {
    wl_proxy_marshal(shell, ShellPong, serial);
}

static void global(void *data, struct wl_registry *registry, uint32_t name, const char *iface, uint32_t version) {
    RuneLinuxPopupGroup *group = data;
    struct PopupWaylandGroup *wl = group->wl;
    if (!strcmp(iface, "wl_compositor") && !wl->compositor) {
        wl->compositor = wl_registry_bind(registry, name, &wl_compositor_interface, SDL_min(version, 4));
    } else if (!strcmp(iface, "xdg_wm_base") && !wl->shell) {
        wl->shell = wl_registry_bind(registry, name, &xdg_wm_base_interface, SDL_min(version, 3));
        static void (*listener[])(void) = { (void (*)(void))ping };
        if (wl->shell) wl_proxy_add_listener(wl->shell, listener, group);
    } else if (!strcmp(iface, "wp_viewporter") && !wl->viewporter) {
        wl->viewporter = wl_registry_bind(registry, name, &wp_viewporter_interface, 1);
    } else if (!strcmp(iface, "wp_fractional_scale_manager_v1") && !wl->fractional) {
        wl->fractional = wl_registry_bind(registry, name, &wp_fractional_scale_manager_v1_interface, 1);
    } else if (!strcmp(iface, "xdg_activation_v1") && version && !wl->activation_name) {
        wl->activation_name = name;
    } else if (!strcmp(iface, "wl_seat")) {
        popup_wl_seat(group, name, version);
    }
}

static void removed(void *data, struct wl_registry *registry, uint32_t name) {
    struct PopupWaylandGroup *wl = ((RuneLinuxPopupGroup *)data)->wl;
    if (name == wl->activation_name) wl->activation_name = 0;
    popup_wl_seat_removed(data, name);
}

static double monotonic_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

static void ready(void *data, struct wl_callback *callback, uint32_t serial) {
    struct PopupWaylandGroup *wl = data;
    wl->ready = true;
    wl->registrySync = NULL;
    wl_callback_destroy(callback);
}

// With timeout zero, drain only bytes already available. Waiting for an initial
// configure is bounded even if a compositor vanishes without closing its socket.
static bool dispatch(struct PopupWaylandGroup *wl, RuneLinuxPopup *initial, int timeout) {
    struct wl_display *display = wl->display;
    double deadline = monotonic_ms() + timeout;
    for (;;) {
        if (wl_display_dispatch_queue_pending(display, wl->queue) < 0) return false;
        if (initial && (initial->configured || initial->done || initial->failed)) return true;
        if (timeout && !initial && wl->ready) return true;
        if (wl_display_prepare_read_queue(display, wl->queue) < 0) {
            if (wl_display_get_error(display)) return false;
            continue;
        }
        struct pollfd pfd = { .fd = wl_display_get_fd(display), .events = POLLIN };
        if (wl_display_flush(display) < 0) {
            if (errno != EAGAIN) { wl_display_cancel_read(display); return false; }
            pfd.events |= POLLOUT;
        }
        int remaining = timeout ? (int)ceil(deadline - monotonic_ms()) : 0;
        if (timeout && remaining <= 0) { wl_display_cancel_read(display); return false; }
        int n = poll(&pfd, 1, remaining);
        if (n <= 0 || !(pfd.revents & POLLIN)) {
            int error = errno;
            wl_display_cancel_read(display);
            if (n < 0 && error == EINTR) continue;
            if (n > 0 && (pfd.revents & POLLOUT) && timeout) continue;
            return !timeout && n >= 0;
        }
        if (wl_display_read_events(display) < 0 && errno != EAGAIN) return false;
        if (!timeout) return wl_display_dispatch_queue_pending(display, wl->queue) >= 0;
    }
}

bool popup_wl_connect(RuneLinuxPopupGroup *group, const SDL_SysWMinfo *info) {
    struct PopupWaylandGroup *wl = calloc(1, sizeof *wl);
    if (!wl) return false;
    group->wl = wl;
    wl->display = info->info.wl.display;
    wl->display_generation = rune_linux_wayland_bind_display(wl->display);
    if (!wl->display_generation) return false;
    wl->owner = info->info.wl.surface;
    if (!wl->display || !wl->owner) return false;
    wl->queue = wl_display_create_queue(wl->display);
    if (!wl->queue) return false;
    struct wl_display *wrapper = wl_proxy_create_wrapper(wl->display);
    if (!wrapper) return false;
    wl_proxy_set_queue((struct wl_proxy *)wrapper, wl->queue);
    wl->registry = wl_display_get_registry(wrapper);
    struct wl_callback *callback = wl_display_sync(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    if (!callback || !wl->registry) {
        if (callback) wl_callback_destroy(callback);
        return false;
    }
    static const struct wl_registry_listener registry_listener = { global, removed };
    static const struct wl_callback_listener sync_listener = { ready };
    wl_registry_add_listener(wl->registry, &registry_listener, group);
    wl_callback_add_listener(callback, &sync_listener, wl);
    // Binding a WindowHandle must never block mapping the parent. Normal SDL
    // turns receive the globals and press serials before the first popup.
    wl->registrySync = callback;
    return wl_display_flush(wl->display) >= 0 || errno == EAGAIN;
}

void popup_wl_disconnect(RuneLinuxPopupGroup *group) {
    struct PopupWaylandGroup *wl = group->wl;
    if (!wl) return;
    if (!popup_wl_alive(wl)) {
        popup_wl_seat_close(group);
        free(wl);
        return;
    }
    if (wl->registrySync) wl_callback_destroy(wl->registrySync);
    popup_wl_seat_close(group);
    drop_proxy(wl, wl->fractional);
    drop_proxy(wl, wl->viewporter);
    drop_proxy(wl, wl->shell);
    if (wl->compositor) wl_compositor_destroy(wl->compositor);
    if (wl->registry) wl_registry_destroy(wl->registry);
    if (wl->queue) wl_event_queue_destroy(wl->queue);
    if (wl->display && !wl->display_dead) wl_display_flush(wl->display);
    free(wl);
}

void popup_wl_pump(RuneLinuxPopupGroup *group) {
    if (group->wl->display_dead || !popup_wl_alive(group->wl)) return;
    popup_wl_sync_inputs(group);
    if (!dispatch(group->wl, NULL, 0)) {
        if (wl_display_get_error(group->wl->display)) popup_wl_abandon(group);
        else for (RuneLinuxPopup *p = group->first; p; p = p->next) p->failed = true;
        return;
    }
    popup_wl_repeat(group);
}

static int32_t narrow(int64_t n) { return (int32_t)SDL_clamp(n, INT32_MIN, INT32_MAX); }

static void clamp_anchor(int32_t *start, int32_t *length, int32_t *offset, int bound, int minimum,
                         bool near, bool far) {
    int32_t original_end = narrow((int64_t)*start + *length);
    int32_t a = SDL_clamp(*start, 0, bound);
    int32_t b = SDL_clamp(original_end, a, bound);
    int32_t len = SDL_max(minimum, b - a);
    a = SDL_min(a, bound - len);
    int32_t leading = narrow((int64_t)*start - a);
    int32_t trailing = narrow((int64_t)original_end - a - len);
    if (near && leading < 0) *offset = narrow((int64_t)*offset + leading);
    if (far && trailing > 0) *offset = narrow((int64_t)*offset + trailing);
    *start = a;
    *length = len;
}

static struct wl_proxy *positioner(RuneLinuxPopup *popup, RuneLinuxPopupPlacement pos) {
    struct PopupWaylandGroup *wl = popup->group->wl;
    struct wl_proxy *wire = wl_proxy_marshal_constructor(wl->shell, ShellCreatePositioner,
                                                          &xdg_positioner_interface, NULL);
    if (!wire) return NULL;
    bool v3 = wl_proxy_get_version(wl->shell) >= 3;
    int minimum = v3 ? 0 : 1;
    int pw, ph;
    if (popup->parent) {
        pw = popup->parent->configuration.width;
        ph = popup->parent->configuration.height;
    } else SDL_GetWindowSize(popup->group->window, &pw, &ph);
    uint32_t a = pos.anchor;
    clamp_anchor(&pos.anchorX, &pos.anchorWidth, &pos.offsetX, SDL_max(1, pw), minimum,
                 a == 3 || a == 5 || a == 6, a == 4 || a == 7 || a == 8);
    clamp_anchor(&pos.anchorY, &pos.anchorHeight, &pos.offsetY, SDL_max(1, ph), minimum,
                 a == 1 || a == 5 || a == 7, a == 2 || a == 6 || a == 8);
    wl_proxy_marshal(wire, PositionerSize, pos.width, pos.height);
    wl_proxy_marshal(wire, PositionerRect, pos.anchorX, pos.anchorY, pos.anchorWidth, pos.anchorHeight);
    wl_proxy_marshal(wire, PositionerAnchor, pos.anchor);
    wl_proxy_marshal(wire, PositionerGravity, pos.gravity);
    wl_proxy_marshal(wire, PositionerConstraints, pos.constraints);
    wl_proxy_marshal(wire, PositionerOffset, pos.offsetX, pos.offsetY);
    if (v3 && pos.reactive) wl_proxy_marshal(wire, PositionerReactive);
    if (v3 && pos.parentWidth > 0 && pos.parentHeight > 0)
        wl_proxy_marshal(wire, PositionerParentSize, pos.parentWidth, pos.parentHeight);
    if (v3 && pos.hasParentSerial) wl_proxy_marshal(wire, PositionerParentSerial, pos.parentSerial);
    return wire;
}

static int pixels(int logical, float scale, uint32_t scale120) {
    if (scale120) return (int)SDL_clamp(((int64_t)logical * scale120 + 60) / 120, 1, 16384);
    return (int)SDL_clamp(round((double)logical * scale), 1, 16384);
}

static RuneLinuxPopupResult size_buffer(RuneLinuxPopup *popup) {
    struct PopupWayland *p = popup->wl;
    RuneLinuxPopupConfiguration cfg = popup->configuration;
    uint32_t version = wl_surface_get_version(p->surface);
    int width = pixels(cfg.width, cfg.scale, p->scale120);
    int height = pixels(cfg.height, cfg.scale, p->scale120);
    if (!p->viewport) {
        if (fabsf(cfg.scale - roundf(cfg.scale)) > 1e-4 || cfg.scale < 1 || cfg.scale > 16 ||
            (cfg.scale > 1 && version < 3)) return RunePopupNoScale;
        int scale = (int)roundf(cfg.scale);
        if ((int64_t)cfg.width * scale != width || (int64_t)cfg.height * scale != height)
            return RunePopupBadGeometry;
    }
    p->geometry_pending = true;
    if (p->drawable) wl_egl_window_resize(p->drawable, width, height, 0, 0);
    else p->drawable = wl_egl_window_create(p->surface, width, height);
    return p->drawable ? RunePopupOK : RunePopupSurfaceFailed;
}

static void configure_popup(void *data, struct wl_proxy *role, int32_t x, int32_t y, int32_t w, int32_t h) {
    RuneLinuxPopup *popup = data;
    struct PopupWayland *p = popup->wl;
    p->x = x;
    p->y = y;
    if (w > 0) p->width = w;
    if (h > 0) p->height = h;
}

static void configure_surface(void *data, struct wl_proxy *surface, uint32_t serial) {
    RuneLinuxPopup *popup = data;
    struct PopupWayland *p = popup->wl;
    // A failed renderer acquisition must leave both ack and geometry unsent.
    // Only the latest configure since the last actual commit is acknowledged.
    p->ack_pending = true;
    popup->configuration = (RuneLinuxPopupConfiguration){
        .x = p->x, .y = p->y, .width = p->width, .height = p->height, .scale = p->scale,
        .serial = serial, .token = p->token
    };
    p->token = 0;
    popup->configured = true;
    if (p->drawable && size_buffer(popup) != RunePopupOK) popup->failed = true;
}

static void repositioned(void *data, struct wl_proxy *role, uint32_t token) {
    RuneLinuxPopup *popup = data;
    popup->wl->token = token;
}

static void preferred_scale(void *data, struct wl_proxy *scale, uint32_t scale120) {
    RuneLinuxPopup *popup = data;
    struct PopupWayland *p = popup->wl;
    if (!scale120 || scale120 == p->scale120) return;
    p->scale120 = scale120;
    p->scale = (float)scale120 / 120;
    if (popup->configuration.width > 0 && popup->configuration.scale != p->scale) {
        popup->configuration.scale = p->scale;
        popup->configured = true;
        if (p->drawable && size_buffer(popup) != RunePopupOK) popup->failed = true;
    }
}

static void popup_done(void *data, struct wl_proxy *role) {
    RuneLinuxPopup *popup = data;
    popup->done = true;
}

RuneLinuxPopupResult popup_wl_open(RuneLinuxPopup *popup, const RuneLinuxPopupPlacement *placement,
                                   const RuneLinuxPopupInput *grab) {
    RuneLinuxPopupGroup *group = popup->group;
    struct PopupWaylandGroup *wl = group->wl;
    if (wl->display_dead || !popup_wl_alive(wl)) return RunePopupBackendFailed;
    popup_wl_sync_inputs(group);
    if (!wl->ready && !dispatch(wl, NULL, 250)) return RunePopupBackendFailed;
    if (!wl->compositor || !wl->shell) return RunePopupNoProtocol;
    if (!wl->viewporter && (placement->scale < 1 || placement->scale > 16 ||
        fabsf(placement->scale - roundf(placement->scale)) > 1e-4 ||
        (placement->scale > 1 && wl_compositor_get_version(wl->compositor) < 3)))
        return RunePopupNoScale;
    if (!popup_egl(group, EGL_PLATFORM_WAYLAND_KHR, wl->display)) return RunePopupNoRenderer;
    struct wl_proxy *owner = NULL;
    if (popup->parent) owner = popup->parent->wl->shell;
#if SDL_VERSION_ATLEAST(2, 0, 22)
    else {
        SDL_SysWMinfo info;
        if (popup_info(group, &info)) owner = (struct wl_proxy *)info.info.wl.xdg_surface;
    }
#endif
    if (!owner) return RunePopupNoParent;
    struct wl_seat *seat = grab ? popup_wl_seat_for_grab(group, grab) : NULL;
    if (grab && (!seat || popup->passive)) return RunePopupBadSerial;
    struct PopupWayland *p = calloc(1, sizeof *p);
    if (!p) return RunePopupBackendFailed;
    popup->wl = p;
    p->width = placement->width;
    p->height = placement->height;
    p->scale = placement->scale;
    p->surface = wl_compositor_create_surface(wl->compositor);
    if (!p->surface) return RunePopupSurfaceFailed;
    if (popup->passive) {
        struct wl_region *empty = wl_compositor_create_region(wl->compositor);
        if (!empty) return RunePopupSurfaceFailed;
        wl_surface_set_input_region(p->surface, empty);
        wl_region_destroy(empty);
    }
    if (wl->viewporter)
        p->viewport = wl_proxy_marshal_constructor(wl->viewporter, GetViewport, &wp_viewport_interface,
                                                   NULL, p->surface);
    if (wl->fractional && p->viewport) {
        p->fractional = wl_proxy_marshal_constructor(wl->fractional, GetFractionalScale,
                                                      &wp_fractional_scale_v1_interface, NULL, p->surface);
        static void (*scale_listener[])(void) = { (void (*)(void))preferred_scale };
        if (p->fractional) wl_proxy_add_listener(p->fractional, scale_listener, popup);
    }
    p->shell = wl_proxy_marshal_constructor(wl->shell, ShellSurface, &xdg_surface_interface, NULL, p->surface);
    if (!p->shell) return RunePopupSurfaceFailed;
    static void (*surface_listener[])(void) = { (void (*)(void))configure_surface };
    wl_proxy_add_listener(p->shell, surface_listener, popup);
    struct wl_proxy *wire = positioner(popup, *placement);
    if (!wire) return RunePopupBackendFailed;
    p->role = wl_proxy_marshal_constructor(p->shell, SurfacePopup, &xdg_popup_interface, NULL, owner, wire);
    release(wire);
    if (!p->role) return RunePopupSurfaceFailed;
    static void (*role_listener[])(void) = {
        (void (*)(void))configure_popup, (void (*)(void))popup_done, (void (*)(void))repositioned
    };
    wl_proxy_add_listener(p->role, role_listener, popup);
    if (grab) {
        wl_proxy_marshal(p->role, PopupGrab, seat, grab->serial);
        popup->grabbed = true;
    }
    wl_surface_commit(p->surface);
    if (!dispatch(wl, popup, 500)) return RunePopupBackendFailed;
    if (popup->done) return grab ? RunePopupBadSerial : RunePopupSurfaceFailed;
    if (popup->failed || !popup->configured) return RunePopupSurfaceFailed;
    RuneLinuxPopupResult result = size_buffer(popup);
    if (result != RunePopupOK) return result;
    if (!popup_drawable(popup, (EGLNativeWindowType)p->drawable)) return RunePopupNoRenderer;
    popup_watch(group, wl_display_get_fd(wl->display));
    return RunePopupOK;
}

RuneLinuxPopupResult popup_wl_move(RuneLinuxPopup *popup, const RuneLinuxPopupPlacement *placement,
                                   uint32_t token) {
    struct PopupWayland *p = popup->wl;
    if (!p || popup->group->wl->display_dead || !popup_wl_alive(popup->group->wl)) return RunePopupBackendFailed;
    if (wl_proxy_get_version(popup->group->wl->shell) < 3) return RunePopupNoReposition;
    float scale = placement->scale;
    if (!isfinite(scale) || scale <= 0) return RunePopupBadGeometry;
    if (!p->viewport && (scale < 1 || scale > 16 || fabsf(scale - roundf(scale)) > 1e-4 ||
        (scale > 1 && wl_surface_get_version(p->surface) < 3))) return RunePopupNoScale;
    struct wl_proxy *wire = positioner(popup, *placement);
    if (!wire) return RunePopupBackendFailed;
    if (!p->scale120) p->scale = scale;
    wl_proxy_marshal(p->role, PopupReposition, wire, token);
    release(wire);
    if (wl_display_flush(popup->group->wl->display) < 0 && errno != EAGAIN) return RunePopupBackendFailed;
    return RunePopupOK;
}

static void frame_ready(void *data, struct wl_callback *frame, uint32_t time) {
    RuneLinuxPopup *popup = data;
    popup->waiting = false;
    popup->wl->frame = NULL;
    wl_callback_destroy(frame);
}

bool popup_wl_frame(RuneLinuxPopup *popup) {
    struct PopupWayland *p = popup->wl;
    if (p->frame || popup->group->wl->display_dead || !popup_wl_alive(popup->group->wl)) return false;
    p->frame = wl_surface_frame(p->surface);
    if (!p->frame) return false;
    static const struct wl_callback_listener listener = { frame_ready };
    wl_callback_add_listener(p->frame, &listener, popup);
    RuneLinuxPopupConfiguration cfg = popup->configuration;
    if (p->ack_pending) {
        wl_proxy_marshal(p->shell, SurfaceAck, cfg.serial);
        wl_proxy_marshal(p->shell, SurfaceGeometry, 0, 0, cfg.width, cfg.height);
        p->ack_pending = false;
    }
    if (p->geometry_pending) {
        if (wl_surface_get_version(p->surface) >= 3)
            wl_surface_set_buffer_scale(p->surface, p->viewport ? 1 : (int)roundf(cfg.scale));
        if (p->viewport) wl_proxy_marshal(p->viewport, ViewportDestination, cfg.width, cfg.height);
        p->geometry_pending = false;
    }
    popup->waiting = true;
    return true;
}

void popup_wl_cancel_frame(RuneLinuxPopup *popup) {
    struct PopupWayland *p = popup->wl;
    if (!p || !p->frame) return;
    if (popup_wl_alive(popup->group->wl)) wl_callback_destroy(p->frame);
    p->frame = NULL;
    popup->waiting = false;
}

void popup_wl_close(RuneLinuxPopup *popup) {
    struct PopupWaylandGroup *wl = popup->group->wl;
    if (!popup_wl_alive(wl)) {
        // The surface and callback are borrowed from the retired display.
        free(popup->wl);
        popup->wl = NULL;
        popup->waiting = false;
        return;
    }
    if (!wl->display_dead && wl_display_get_error(wl->display)) popup_wl_abandon(popup->group);
    popup_wl_sync_inputs(popup->group);
    struct PopupWayland *p = popup->wl;
    if (!p) return;
    popup_wl_seat_forget(popup);
    popup_wl_cancel_frame(popup);
    if (p->drawable) wl_egl_window_destroy(p->drawable);
    drop_proxy(wl, p->fractional);
    drop_proxy(wl, p->viewport);
    drop_proxy(wl, p->role);
    drop_proxy(wl, p->shell);
    if (p->surface) {
        if (wl->display_dead) wl_proxy_destroy((struct wl_proxy *)p->surface);
        else wl_surface_destroy(p->surface);
    }
    if (!wl->display_dead) wl_display_flush(wl->display);
    free(p);
    popup->wl = NULL;
}

// The SDL connection is borrowed. Once it fails, release the client objects
// locally, newest child first, without queuing any destroy request on the fd.
void popup_wl_abandon(RuneLinuxPopupGroup *group) {
    if (group->wl->display_dead) return;
    group->wl->display_dead = true;
    popup_unwatch(group);
    for (RuneLinuxPopup *p = group->first; p; p = p->next) {
        p->failed = true;
        p->configured = false;
        p->mapped = false;
        popup_release_drawable(p);
        popup_wl_close(p);
    }
}
#endif

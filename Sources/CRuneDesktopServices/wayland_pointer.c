#if defined(__linux__) && !defined(__ANDROID__)
#include "wayland_pointer.h"
#include <errno.h>
#include <math.h>
#include <string.h>

/* Private-code descriptors from wayland-protocols (pointer-warp-v1,
   relative-pointer-unstable-v1 and pointer-constraints-unstable-v1).
   Namespace interface symbols independently of SDL and GTK. */
#define wp_pointer_warp_v1_interface rune_pointer_warp_interface
#define zwp_pointer_constraints_v1_interface rune_pointer_constraints_interface
#define zwp_locked_pointer_v1_interface rune_locked_pointer_interface
#define zwp_confined_pointer_v1_interface rune_confined_pointer_interface
#define zwp_relative_pointer_manager_v1_interface rune_relative_pointer_manager_interface
#define zwp_relative_pointer_v1_interface rune_relative_pointer_interface
#include "WaylandPointerWarp.inc"
#include "WaylandPointerConstraints.inc"
#include "WaylandPointerRelative.inc"

static void release(struct wl_proxy **slot) {
    if (!*slot) return;
    wl_proxy_marshal_flags(*slot, 0, NULL, 1, WL_MARSHAL_FLAG_DESTROY);
    *slot = NULL;
}

static int flush(struct wl_display *display) {
    return wl_display_flush(display) >= 0 || errno == EAGAIN;
}

void rune_pointer_global(struct RuneWaylandPointer *p, struct wl_registry *registry, uint32_t name,
                         const char *type, uint32_t version) {
    if (version < 1) return;
    if (!p->warp && !strcmp(type, rune_pointer_warp_interface.name)) {
        p->warp = wl_registry_bind(registry, name, &rune_pointer_warp_interface, 1);
        p->warp_name = name;
    } else if (!p->constraints && !strcmp(type, rune_pointer_constraints_interface.name)) {
        p->constraints = wl_registry_bind(registry, name, &rune_pointer_constraints_interface, 1);
        p->constraints_name = name;
    } else if (!p->relative_manager && !strcmp(type, rune_relative_pointer_manager_interface.name)) {
        p->relative_manager = wl_registry_bind(registry, name, &rune_relative_pointer_manager_interface, 1);
        p->relative_name = name;
    }
}

void rune_pointer_remove(struct RuneWaylandPointer *p, uint32_t name) {
    if (p->warp_name == name) release(&p->warp);
    if (p->constraints_name == name) release(&p->constraints);
    if (p->relative_name == name) release(&p->relative_manager);
}

static void ungrab(struct RuneWaylandPointer *p) {
    release(&p->constraint);
    p->constrained = NULL;
    p->grab_mode = 0;
    p->grab_owner = 0;
}

static void unobserve(struct RuneWaylandPointer *p) {
    release(&p->relative);
    p->observed = NULL;
    p->relative_owner = 0;
    p->sink = NULL;
}

void rune_pointer_reset(struct RuneWaylandPointer *p) {
    unobserve(p);
    ungrab(p);
    p->focus = NULL;
    p->pointer_enter_serial = 0;
}

void rune_pointer_close(struct RuneWaylandPointer *p) {
    rune_pointer_reset(p);
    release(&p->warp);
    release(&p->constraints);
    release(&p->relative_manager);
}

int rune_pointer_position(struct RuneWaylandPointer *p, struct wl_display *display, struct wl_pointer *pointer,
                          struct wl_surface *surface, double x, double y, int width, int height) {
    // Wayland fixed coordinates have a signed 24-bit integral part.
    if (!surface || !pointer || !isfinite(x) || !isfinite(y) ||
        x < -8388608 || y < -8388608 || x > 8388607.99609375 || y > 8388607.99609375) return -2;
    if (p->constraint && p->grab_mode == 2 && p->constrained == surface) {
        // A locked pointer receives a double-buffered unlock hint even
        // when this compositor lacks wp_pointer_warp_v1.
        wl_proxy_marshal_flags(p->constraint, 1, NULL, 1, 0, wl_fixed_from_double(x), wl_fixed_from_double(y));
        wl_surface_commit(surface);
        return flush(display);
    }
    if (!p->warp) return -1;
    if (x < 0 || y < 0 || x >= width || y >= height) return -2;
    if (p->focus != surface) return -3;
    wl_proxy_marshal_flags(p->warp, 1, NULL, 1, 0, surface, pointer,
                           wl_fixed_from_double(x), wl_fixed_from_double(y), p->pointer_enter_serial);
    return flush(display);
}

// Persistent constraints can be deactivated and reactivated by the compositor
// as focus crosses a surface. Their lifetime is owned by the grab request.
static void constraint_event(void *data, struct wl_proxy *proxy) { (void)data; (void)proxy; }
static void (*const constraint_events[])(void) = {
    (void (*)(void))constraint_event, (void (*)(void))constraint_event
};

int rune_pointer_grab(struct RuneWaylandPointer *p, struct wl_display *display, struct wl_pointer *pointer,
                      struct wl_surface *surface, uint32_t owner, int mode) {
    if (!mode) {
        if (p->grab_owner == owner) ungrab(p);
        return flush(display);
    }
    if (!pointer || !surface || !owner || !p->constraints || (mode != 1 && mode != 2)) return 0;
    if (p->grab_owner == owner && p->constrained == surface && p->grab_mode == mode) return 1;
    ungrab(p);
    const struct wl_interface *interface = mode == 2 ? &rune_locked_pointer_interface : &rune_confined_pointer_interface;
    p->constraint = wl_proxy_marshal_flags(p->constraints, mode == 2 ? 1 : 2, interface, 1, 0,
                                            NULL, surface, pointer, NULL, 2u /* persistent */);
    if (!p->constraint || wl_proxy_add_listener(p->constraint, (void (**)(void))constraint_events, p) < 0 || !flush(display)) {
        ungrab(p);
        return 0;
    }
    p->grab_owner = owner;
    p->constrained = surface;
    p->grab_mode = mode;
    return 1;
}

static void relative_motion(void *data, struct wl_proxy *proxy, uint32_t hi, uint32_t lo,
                            wl_fixed_t dx, wl_fixed_t dy, wl_fixed_t raw_dx, wl_fixed_t raw_dy) {
    (void)hi; (void)lo; (void)dx; (void)dy;
    struct RuneWaylandPointer *p = data;
    if (p->sink && proxy == p->relative && p->focus == p->observed) {
        p->sink(p->relative_owner, p->wake_type, wl_fixed_to_double(raw_dx), wl_fixed_to_double(raw_dy), 1);
    }
}

static void (*const relative_events[])(void) = { (void (*)(void))relative_motion };
int rune_pointer_relative(struct RuneWaylandPointer *p, struct wl_display *display, struct wl_pointer *pointer,
                          struct wl_surface *surface, uint32_t owner, uint32_t wake_type, RuneWaylandRelativeSink sink) {
    if (!sink) {
        if (p->relative_owner == owner) unobserve(p);
        return flush(display);
    }
    if (!pointer || !surface || !owner || !p->relative_manager) return 0;
    if (p->relative_owner == owner && p->observed == surface && p->wake_type == wake_type && p->sink == sink) return 1;
    unobserve(p);
    // Relative-only movement must wake SDL_WaitEvent even when a lock
    // suppresses ordinary wl_pointer.motion on SDL's own seat.
    struct wl_proxy *wrapper = wl_proxy_create_wrapper(p->relative_manager);
    if (!wrapper) return 0;
    wl_proxy_set_queue(wrapper, NULL);
    p->relative = wl_proxy_marshal_flags(wrapper, 1, &rune_relative_pointer_interface, 1, 0, NULL, pointer);
    wl_proxy_wrapper_destroy(wrapper);
    if (!p->relative || wl_proxy_add_listener(p->relative, (void (**)(void))relative_events, p) < 0 || !flush(display)) {
        unobserve(p);
        return 0;
    }
    p->relative_owner = owner;
    p->observed = surface;
    p->wake_type = wake_type;
    p->sink = sink;
    return 1;
}
#endif

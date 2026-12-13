#if defined(__linux__) && !defined(__ANDROID__)
#define _POSIX_C_SOURCE 200809L
#include "LinuxMenuInternal.h"
#include "WaylandSync.h"
#include <X11/Xlib-xcb.h>
#include <xcb/xcb.h>
#include <string.h>

// KDE appmenu.xml. The manager release request was introduced in v2.
// Per-surface release and set_address are available in both versions.
static const struct wl_message appmenu_requests[] = {
    {"set_address", "ss", NULL}, {"release", "", NULL}
};
static const struct wl_interface appmenu = {"org_kde_kwin_appmenu", 2, 2, appmenu_requests, 0, NULL};
static const struct wl_interface *create_types[] = {&appmenu, &wl_surface_interface};
static const struct wl_message manager_requests[] = {
    {"create", "no", create_types}, {"release", "2", NULL}
};
static const struct wl_interface manager = {"org_kde_kwin_appmenu_manager", 2, 2, manager_requests, 0, NULL};

// SDL's event thread owns these connections. Share one lazy manager binding
// or set of interned atoms while at least one menu uses the display.
typedef struct MenuDisplay {
    struct MenuDisplay *next;
    unsigned refs;
    struct wl_display *wl;
    uint64_t generation, epoch;
    uint32_t global, version;
    struct wl_registry *registry;
    struct wl_event_queue *queue;
    struct wl_proxy *manager;
    xcb_connection_t *x;
    xcb_atom_t service, path, utf8;
} MenuDisplay;
static MenuDisplay *displays;

struct RuneMenuTarget {
    MenuDisplay *display;
    struct wl_surface *surface;
    struct wl_proxy *menu;
    uint64_t epoch;
    xcb_window_t xid;
    char *service, *path;
};

static bool live(MenuDisplay *display) {
    if (!display->wl) return xcb_connection_has_error(display->x) == 0;
    return rune_linux_wayland_display_matches(display->wl, display->generation) &&
           !wl_display_get_error(display->wl);
}

static void global(void *data, struct wl_registry *registry, uint32_t name, const char *iface, uint32_t version) {
    (void)registry;
    MenuDisplay *d = data;
    if (version && !d->global && strcmp(iface, manager.name) == 0) {
        d->global = name;
        d->version = MIN(version, 2u);
    }
}

static void release_manager(MenuDisplay *d) {
    if (d->manager && live(d)) {
        if (d->version >= 2) wl_proxy_marshal(d->manager, 1);
        wl_proxy_destroy(d->manager);
    }
    d->manager = NULL;
}

static void removed(void *data, struct wl_registry *registry, uint32_t name) {
    (void)registry;
    MenuDisplay *d = data;
    if (name == d->global) {
        release_manager(d);
        d->global = 0;
        ++d->epoch;
    }
}

static void release_wayland(MenuDisplay *d) {
    if (!live(d)) return;
    release_manager(d);
    if (d->registry) wl_registry_destroy(d->registry);
    if (d->queue) wl_event_queue_destroy(d->queue);
    if (live(d)) wl_display_flush(d->wl);
}

static bool discover(MenuDisplay *d) {
    static const struct wl_registry_listener listener = {global, removed};
    if (!live(d)) return false;
    d->queue = wl_display_create_queue(d->wl);
    if (!d->queue) return false;
    struct wl_display *wrapper = wl_proxy_create_wrapper(d->wl);
    if (!wrapper) return false;
    wl_proxy_set_queue((struct wl_proxy *)wrapper, d->queue);
    d->registry = wl_display_get_registry(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    return d->registry && !wl_registry_add_listener(d->registry, &listener, d) &&
        rune_wayland_sync_queue(d->wl, d->queue, rune_sync_now_ms() + RuneWaylandSyncTimeoutMs) == RuneSyncDone &&
        d->global && live(d);
}

static xcb_atom_t atom(xcb_connection_t *x, const char *name) {
    xcb_intern_atom_cookie_t cookie = xcb_intern_atom(x, 0, (uint16_t)strlen(name), name);
    g_autofree xcb_intern_atom_reply_t *reply = xcb_intern_atom_reply(x, cookie, NULL);
    return reply ? reply->atom : XCB_ATOM_NONE;
}

static MenuDisplay *acquire(struct wl_display *wl, xcb_connection_t *x) {
    uint64_t generation = wl ? rune_linux_wayland_bind_display(wl) : 0;
    if (wl && !generation) return NULL;
    for (MenuDisplay *d = displays; d; d = d->next) {
        if (d->wl == wl && d->x == x && d->generation == generation) {
            if (!live(d)) return NULL;
            ++d->refs;
            return d;
        }
    }
    MenuDisplay *d = g_new0(MenuDisplay, 1);
    d->wl = wl;
    d->generation = generation;
    d->x = x;
    if (wl) {
        if (!discover(d)) { release_wayland(d); g_free(d); return NULL; }
    } else {
        d->service = atom(x, "_KDE_NET_WM_APPMENU_SERVICE_NAME");
        d->path = atom(x, "_KDE_NET_WM_APPMENU_OBJECT_PATH");
        d->utf8 = atom(x, "UTF8_STRING");
        if (!d->service || !d->path || !d->utf8) { g_free(d); return NULL; }
    }
    d->refs = 1;
    d->next = displays;
    displays = d;
    return d;
}

RuneMenuTarget *rune_menu_target_create(RuneLinuxNativeHandles handles) {
    if (!handles.display) return NULL;
    struct wl_display *wl = NULL;
    xcb_connection_t *x = NULL;
    if (handles.surface) {
        wl = handles.display;
    } else {
        if (!handles.xid || handles.xid > UINT32_MAX) return NULL;
        x = XGetXCBConnection(handles.display);
        if (!x || xcb_connection_has_error(x)) return NULL;
    }
    MenuDisplay *display = acquire(wl, x);
    if (!display) return NULL;
    RuneMenuTarget *target = g_new0(RuneMenuTarget, 1);
    target->display = display;
    target->surface = handles.surface;
    target->xid = (uint32_t)handles.xid;
    return target;
}

static bool x_property(RuneMenuTarget *target, xcb_atom_t atom_id, const char *value) {
    MenuDisplay *d = target->display;
    xcb_void_cookie_t cookie = xcb_change_property_checked(d->x, XCB_PROP_MODE_REPLACE, target->xid,
                                                           atom_id, d->utf8, 8, (uint32_t)strlen(value), value);
    g_autofree xcb_generic_error_t *error = xcb_request_check(d->x, cookie);
    return !error && live(d);
}

static void remove_properties(RuneMenuTarget *target) {
    MenuDisplay *d = target->display;
    if (!live(d)) return;
    xcb_atom_t atoms[] = {d->service, d->path};
    for (size_t i = 0; i < G_N_ELEMENTS(atoms); ++i) {
        xcb_void_cookie_t removal = xcb_delete_property_checked(d->x, target->xid, atoms[i]);
        xcb_discard_reply(d->x, removal.sequence);
    }
    xcb_flush(d->x);
}

bool rune_menu_target_set(RuneMenuTarget *target, const char *service, const char *path) {
    MenuDisplay *d = target->display;
    if (!service || !*service || !path || !*path || !live(d)) return false;
    if (d->wl) {
        // SDL reads the socket. Dispatch only this display's menu events.
        // Re-offering the same global name still invalidates prior proxies.
        if (wl_display_dispatch_queue_pending(d->wl, d->queue) < 0 || !live(d)) return false;
        if (target->menu && target->epoch != d->epoch) rune_menu_target_clear(target);
        if (!d->global) return false;
    }
    if (target->service && !strcmp(target->service, service) && !strcmp(target->path, path)) return true;
    if (d->wl) {
        if (!d->manager) d->manager = wl_registry_bind(d->registry, d->global, &manager, d->version);
        if (!d->manager || !live(d)) return false;
        if (!target->menu) {
            target->epoch = d->epoch;
            target->menu = wl_proxy_marshal_constructor_versioned(d->manager, 0, &appmenu,
                                                                  d->version, NULL, target->surface);
            if (!target->menu) return false;
        }
        if (!live(d)) return false;
        wl_proxy_marshal(target->menu, 0, service, path);
        if (!live(d) || (wl_display_flush(d->wl) < 0 && errno != EAGAIN)) return false;
    } else if (!x_property(target, d->service, service) || !x_property(target, d->path, path) ||
               xcb_flush(d->x) <= 0) {
        // Never leave only the service name behind after a partial write.
        remove_properties(target);
        g_clear_pointer(&target->service, g_free);
        g_clear_pointer(&target->path, g_free);
        return false;
    }
    g_free(target->service);
    g_free(target->path);
    target->service = g_strdup(service);
    target->path = g_strdup(path);
    return true;
}

void rune_menu_target_clear(RuneMenuTarget *target) {
    MenuDisplay *d = target->display;
    if (d->wl) {
        if (target->menu && live(d)) {
            wl_proxy_marshal(target->menu, 1);
            wl_proxy_destroy(target->menu);
            if (live(d)) wl_display_flush(d->wl);
        }
        target->menu = NULL;
    } else if (target->service) {
        remove_properties(target);
    }
    g_clear_pointer(&target->service, g_free);
    g_clear_pointer(&target->path, g_free);
}

void rune_menu_target_destroy(RuneMenuTarget *target) {
    if (!target) return;
    rune_menu_target_clear(target);
    MenuDisplay *d = target->display;
    g_free(target);
    if (--d->refs) return;
    MenuDisplay **link = &displays;
    while (*link != d) link = &(*link)->next;
    *link = d->next;
    if (d->wl) release_wayland(d);
    g_free(d);
}
#endif

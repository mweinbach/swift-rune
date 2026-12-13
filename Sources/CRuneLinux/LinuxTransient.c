#if defined(__linux__) && !defined(__ANDROID__)
/* Pre-map transient parent + modal hints (upstream 5c98fb07e: platform/wayland/transient{,/wire}.rs,
 * platform/x11/transient.rs). X11 commits WM_TRANSIENT_FOR (+ _NET_WM_STATE_MODAL) on the still
 * hidden window and syncs before SDL maps it. Wayland imports a foreign xdg_foreign_v2 handle
 * (zxdg_importer_v2 + set_parent_of, then a bounded wl_display.sync to catch an immediate
 * `destroyed`) or parents an in-process toplevel with xdg_toplevel.set_parent, and marks it modal
 * with xdg_wm_dialog_v1, before the window's first buffer commit. */
#include "RuneLinuxWayland.h"
#include "CRuneLinux.h"
#include <SDL2/SDL_syswm.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#ifdef SDL_VIDEO_DRIVER_X11
#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <X11/Xutil.h>
#endif
#ifdef SDL_VIDEO_DRIVER_WAYLAND
#include "WaylandSync.h"
#endif

enum { OutcomeNone = 0, OutcomeApplied = 1, OutcomeParentGone = 2, OutcomeUnsupported = 3 };

/* Per-window attach state, kept until rune_linux_transient_release. */
typedef struct TransientSlot {
    uint32_t window_id;
    int32_t outcome;
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    struct TransientController *controller;
    struct wl_proxy *imported;
    struct wl_proxy *dialog;
    bool destroyed; /* zxdg_imported_v2.destroyed, written on the private queue */
#endif
    struct TransientSlot *next;
} TransientSlot;

static _Thread_local TransientSlot *slots;

static TransientSlot *slot_for(uint32_t id, bool create) {
    for (TransientSlot *s = slots; s; s = s->next)
        if (s->window_id == id) return s;
    if (!create) return NULL;
    TransientSlot *s = calloc(1, sizeof *s);
    if (!s) return NULL;
    s->window_id = id;
    s->next = slots;
    slots = s;
    return s;
}

static SDL_Window *native(RuneLinuxWindow *host, SDL_SysWMinfo *info) {
    SDL_Window *window = host ? SDL_GetWindowFromID(rune_linux_id(host)) : NULL;
    SDL_VERSION(&info->version);
    return window && SDL_GetWindowWMInfo(window, info) ? window : NULL;
}

#ifdef SDL_VIDEO_DRIVER_X11
static bool x_failed;
static int note_x_error(Display *display, XErrorEvent *event) {
    (void)display; (void)event;
    x_failed = true;
    return 0;
}

static int32_t x11_apply(Display *display, Window child, Window parent, bool modal) {
    if (parent == 0 || parent == child) return OutcomeParentGone;
    XSync(display, False);
    x_failed = false;
    int (*previous)(Display *, XErrorEvent *) = XSetErrorHandler(note_x_error);
    XWindowAttributes attributes;
    Status alive = XGetWindowAttributes(display, parent, &attributes);
    XSync(display, False);
    int32_t outcome = OutcomeApplied;
    if (!alive || x_failed) {
        outcome = OutcomeParentGone;
    } else {
        XSetTransientForHint(display, child, parent);
        if (modal) {
            Atom state = XInternAtom(display, "_NET_WM_STATE", False);
            Atom modal_atom = XInternAtom(display, "_NET_WM_STATE_MODAL", False);
            if (state != None && modal_atom != None) {
                /* merge_atom_property: keep existing atoms once, in order, then append MODAL. */
                Atom type = None; int format = 0;
                unsigned long count = 0, after = 0;
                unsigned char *data = NULL;
                long merged[65]; unsigned long n = 0; bool seen = false;
                if (XGetWindowProperty(display, child, state, 0, 64, False, XA_ATOM, &type, &format, &count,
                                       &after, &data) == Success && data && format == 32) {
                    const long *atoms = (const long *)data;
                    for (unsigned long i = 0; i < count && n < 64; ++i) {
                        if (!atoms[i]) continue;
                        bool repeat = false;
                        for (unsigned long j = 0; j < n; ++j) repeat |= merged[j] == atoms[i];
                        if (repeat) continue;
                        seen |= atoms[i] == (long)modal_atom;
                        merged[n++] = atoms[i];
                    }
                }
                if (data) XFree(data);
                if (!seen) merged[n++] = (long)modal_atom;
                XChangeProperty(display, child, state, XA_ATOM, 32, PropModeReplace, (unsigned char *)merged, (int)n);
            }
        }
        XSync(display, False);
        if (x_failed) outcome = OutcomeParentGone;
    }
    XSetErrorHandler(previous);
    return outcome;
}
#endif

#ifdef SDL_VIDEO_DRIVER_WAYLAND
/* Hand-written xdg-foreign-unstable-v2 + xdg-dialog-v1 protocol metadata (private symbol names so a
 * statically linked SDL or toolkit can't collide). Object arguments typed NULL accept any object. */
extern const struct wl_interface wl_surface_interface;
static const struct wl_interface rune_zxdg_imported_v2_interface;
static const struct wl_interface rune_xdg_dialog_v1_interface;

static const struct wl_interface *transient_types[] = {
    NULL,
    &rune_zxdg_imported_v2_interface, NULL,  /* import_toplevel: new_id, string */
    &wl_surface_interface,                   /* set_parent_of: object */
    &rune_xdg_dialog_v1_interface, NULL,     /* get_xdg_dialog: new_id, object xdg_toplevel */
};

static const struct wl_message importer_requests[] = {
    { "destroy", "", transient_types + 0 },
    { "import_toplevel", "ns", transient_types + 1 },
};
static const struct wl_interface rune_zxdg_importer_v2_interface = {
    "zxdg_importer_v2", 1, 2, importer_requests, 0, NULL,
};
static const struct wl_message imported_requests[] = {
    { "destroy", "", transient_types + 0 },
    { "set_parent_of", "o", transient_types + 3 },
};
static const struct wl_message imported_events[] = {
    { "destroyed", "", transient_types + 0 },
};
static const struct wl_interface rune_zxdg_imported_v2_interface = {
    "zxdg_imported_v2", 1, 2, imported_requests, 1, imported_events,
};
static const struct wl_message wm_dialog_requests[] = {
    { "destroy", "", transient_types + 0 },
    { "get_xdg_dialog", "no", transient_types + 4 },
};
static const struct wl_interface rune_xdg_wm_dialog_v1_interface = {
    "xdg_wm_dialog_v1", 1, 2, wm_dialog_requests, 0, NULL,
};
static const struct wl_message dialog_requests[] = {
    { "destroy", "", transient_types + 0 },
    { "set_modal", "", transient_types + 0 },
    { "unset_modal", "", transient_types + 0 },
};
static const struct wl_interface rune_xdg_dialog_v1_interface = {
    "xdg_dialog_v1", 1, 3, dialog_requests, 0, NULL,
};

enum { RequestDestroy = 0, ImporterImport = 1, ImportedSetParentOf = 1, WmDialogGet = 1, DialogSetModal = 1,
       ToplevelSetParent = 1 };

/* A host can reconnect or adopt a second display on the same window thread.
 * Never send a request on the wrong connection, even when both connections
 * use the same object id. A failed connection stays disarmed until shutdown. */
typedef struct TransientController {
    struct wl_display *display;
    uint64_t display_generation;
    struct wl_event_queue *queue;
    struct wl_proxy *importer, *wm_dialog;
    bool dead, unavailable;
    struct TransientController *next;
} TransientController;

static _Thread_local TransientController *controllers;

static void drop_proxy(struct wl_proxy **proxy, bool send) {
    if (!*proxy) return;
    if (send) wl_proxy_marshal(*proxy, RequestDestroy);
    wl_proxy_destroy(*proxy);
    *proxy = NULL;
}

static void drop_guards(TransientSlot *slot, bool send) {
    // The child dialog goes before its foreign import, both before the
    // window's xdg_toplevel and wl_surface.
    drop_proxy(&slot->dialog, send);
    drop_proxy(&slot->imported, send);
}

static void drop_manager(TransientController *c, bool send) {
    drop_proxy(&c->wm_dialog, send);
    drop_proxy(&c->importer, send);
    if (c->queue) wl_event_queue_destroy(c->queue);
    c->queue = NULL;
}

static void mark_dead(TransientController *c) {
    if (!c || c->dead) return;
    c->dead = true;
    if (!rune_linux_wayland_display_matches(c->display, c->display_generation)) return;
    // The display owner calls this *before* disconnecting. Dispose the local
    // wrappers without emitting a single protocol request and leave a marker.
    for (TransientSlot *slot = slots; slot; slot = slot->next)
        if (slot->controller == c) drop_guards(slot, false);
    drop_manager(c, false);
}

static bool drain(TransientController *c) {
    if (!c || c->dead || c->unavailable) return false;
    if (!rune_linux_wayland_display_matches(c->display, c->display_generation) || wl_display_get_error(c->display) ||
        wl_display_dispatch_queue_pending(c->display, c->queue) < 0) {
        mark_dead(c);
        return false;
    }
    return true;
}

static bool flush(TransientController *c) {
    if (!c || c->dead || !rune_linux_wayland_display_matches(c->display, c->display_generation)) return false;
    if (wl_display_flush(c->display) >= 0 || errno == EAGAIN) return true;
    mark_dead(c);
    return false;
}

static void global(void *data, struct wl_registry *registry, uint32_t name,
                   const char *interface, uint32_t version) {
    TransientController *c = data;
    if (!version) return;
    if (!c->importer && !strcmp(interface, rune_zxdg_importer_v2_interface.name))
        c->importer = wl_registry_bind(registry, name, &rune_zxdg_importer_v2_interface, 1);
    else if (!c->wm_dialog && !strcmp(interface, rune_xdg_wm_dialog_v1_interface.name))
        c->wm_dialog = wl_registry_bind(registry, name, &rune_xdg_wm_dialog_v1_interface, 1);
}

static void removed(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data; (void)registry; (void)name;
}

static void imported_destroyed(void *data, struct wl_proxy *imported) {
    (void)imported;
    *(bool *)data = true;
}

// Dispatch transient notifications while catching an immediate rejection.
static enum RuneWaylandSyncResult sync_roundtrip(TransientController *c, int timeout_ms) {
    if (c->dead || !rune_linux_wayland_display_matches(c->display, c->display_generation)) return RuneSyncFailed;
    return rune_wayland_sync_queue(c->display, c->queue, rune_sync_now_ms() + timeout_ms);
}

static TransientController *controller_for(struct wl_display *display) {
    for (TransientController *c = controllers; c; c = c->next)
        if (c->display == display && rune_linux_wayland_display_matches(c->display, c->display_generation)) return c;
    return NULL;
}

static TransientController *open_controller(struct wl_display *display) {
    if (!rune_linux_wayland_display_alive(display)) return NULL;
    TransientController *c = controller_for(display);
    if (c) return drain(c) ? c : NULL;
    c = calloc(1, sizeof(*c));
    if (!c) return NULL;
    c->display = display;
    c->display_generation = rune_linux_wayland_bind_display(display);
    if (!c->display_generation) { free(c); return NULL; }
    c->next = controllers;
    controllers = c;
    if (wl_display_get_error(display)) { mark_dead(c); return NULL; }
    c->queue = wl_display_create_queue(display);
    struct wl_display *wrapper = c->queue ? wl_proxy_create_wrapper(display) : NULL;
    if (!wrapper) goto failed;
    wl_proxy_set_queue((struct wl_proxy *)wrapper, c->queue);
    struct wl_registry *registry = wl_display_get_registry(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    if (!registry) goto failed;
    static const struct wl_registry_listener listener = {global, removed};
    enum RuneWaylandSyncResult sync = wl_registry_add_listener(registry, &listener, c) ? RuneSyncFailed : sync_roundtrip(c, 250);
    wl_registry_destroy(registry);
    if (sync != RuneSyncDone) goto failed;
    return c;
failed:
    if (wl_display_get_error(display)) mark_dead(c);
    else { drop_manager(c, true); c->unavailable = true; }
    return NULL;
}

static struct wl_proxy *set_modal(TransientController *c, struct wl_proxy *toplevel) {
    if (!c->wm_dialog || !toplevel) return NULL;
    struct wl_proxy *dialog = wl_proxy_marshal_constructor(c->wm_dialog, WmDialogGet,
        &rune_xdg_dialog_v1_interface, NULL, toplevel);
    if (dialog) wl_proxy_marshal(dialog, DialogSetModal);
    return dialog;
}

static int32_t wayland_apply(TransientSlot *slot, const SDL_SysWMinfo *info, int32_t kind,
                             const char *handle, const SDL_SysWMinfo *parent_info, bool modal) {
    struct wl_proxy *child = NULL, *parent = NULL;
#if SDL_VERSION_ATLEAST(2, 0, 22)
    child = (struct wl_proxy *)info->info.wl.xdg_toplevel;
    if (parent_info) parent = (struct wl_proxy *)parent_info->info.wl.xdg_toplevel;
#endif
    if (kind == 1) {
        if (!handle || !*handle) return OutcomeParentGone;
        if (!info->info.wl.surface) return OutcomeUnsupported;
    } else if (kind == 3) {
        if (!child || !parent || parent_info->info.wl.display != info->info.wl.display)
            return OutcomeUnsupported;
        if (child == parent) return OutcomeParentGone;
    } else return OutcomeUnsupported;
    TransientController *c = open_controller(info->info.wl.display);
    if (!c) return OutcomeUnsupported;
    slot->controller = c;
    if (kind == 1) {
        if (!c->importer) return OutcomeUnsupported;
        slot->destroyed = false;
        slot->imported = wl_proxy_marshal_constructor(c->importer, ImporterImport,
            &rune_zxdg_imported_v2_interface, NULL, handle);
        if (!slot->imported) return OutcomeUnsupported;
        static const struct { void (*destroyed)(void *, struct wl_proxy *); } listener = {imported_destroyed};
        if (wl_proxy_add_listener(slot->imported, (void (**)(void))&listener, &slot->destroyed)) {
            drop_guards(slot, true);
            flush(c);
            return OutcomeUnsupported;
        }
        wl_proxy_marshal(slot->imported, ImportedSetParentOf, info->info.wl.surface);
        enum RuneWaylandSyncResult sync = sync_roundtrip(c, 250);
        if (sync == RuneSyncFailed && wl_display_get_error(c->display)) mark_dead(c);
        if (slot->destroyed || sync == RuneSyncFailed) {
            drop_guards(slot, !c->dead);
            flush(c);
            return slot->destroyed ? OutcomeParentGone : OutcomeUnsupported;
        }
    } else wl_proxy_marshal(child, ToplevelSetParent, parent);
    if (modal) slot->dialog = set_modal(c, child);
    return flush(c) ? OutcomeApplied : OutcomeUnsupported;
}
#endif

int32_t rune_linux_transient_attach(RuneLinuxWindow *host, int32_t kind, const char *handle, uint32_t xid,
                                    RuneLinuxWindow *parent, bool modal) {
    SDL_SysWMinfo info;
    if (!native(host, &info)) return OutcomeUnsupported;
    TransientSlot *slot = slot_for(rune_linux_id(host), true);
    if (!slot) return OutcomeUnsupported;
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    if (slot->controller && (slot->controller->dead ||
        !rune_linux_wayland_display_matches(slot->controller->display, slot->controller->display_generation))) return OutcomeUnsupported;
#endif
    if (slot->outcome != OutcomeNone) return slot->outcome;
    SDL_SysWMinfo parent_info;
    memset(&parent_info, 0, sizeof parent_info);
    bool has_parent = kind == 3 && parent && native(parent, &parent_info);
    if (kind == 3 && !has_parent) return slot->outcome = OutcomeParentGone;
    int32_t outcome = OutcomeUnsupported;
#ifdef SDL_VIDEO_DRIVER_X11
    if (info.subsystem == SDL_SYSWM_X11) {
        if (kind == 2) outcome = x11_apply(info.info.x11.display, info.info.x11.window, (Window)xid, modal);
        else if (kind == 3 && parent_info.subsystem == SDL_SYSWM_X11)
            outcome = x11_apply(info.info.x11.display, info.info.x11.window, parent_info.info.x11.window, modal);
    }
#endif
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    if (info.subsystem == SDL_SYSWM_WAYLAND) {
#if SDL_VERSION_ATLEAST(2, 0, 22)
        /* SDL creates the xdg_toplevel on ShowWindow: attach once it exists, before the first buffer. */
        if (!info.info.wl.xdg_toplevel && kind != 2) return OutcomeNone;
#endif
        if (kind == 3 && parent_info.subsystem != SDL_SYSWM_WAYLAND) outcome = OutcomeUnsupported;
        else outcome = wayland_apply(slot, &info, kind, handle, has_parent ? &parent_info : NULL, modal);
    }
#endif
    (void)handle; (void)xid; (void)modal;
    return slot->outcome = outcome;
}

int32_t rune_linux_transient_outcome(RuneLinuxWindow *host) {
    TransientSlot *slot = host ? slot_for(rune_linux_id(host), false) : NULL;
    return slot ? slot->outcome : OutcomeNone;
}

static void release_slot(TransientSlot *slot) {
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    TransientController *c = slot->controller;
    if (c && drain(c)) {
        drop_guards(slot, true);
        flush(c);
    }
#else
    (void)slot;
#endif
}

void rune_linux_transient_release(RuneLinuxWindow *host) {
    if (!host) return;
    uint32_t id = rune_linux_id(host);
    for (TransientSlot **link = &slots; *link; link = &(*link)->next) {
        TransientSlot *slot = *link;
        if (slot->window_id != id) continue;
        release_slot(slot);
        *link = slot->next;
        free(slot);
        return;
    }
}

void rune_linux_transient_mark_display_dead(RuneLinuxWindow *host) {
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    SDL_SysWMinfo info = {0};
    if (native(host, &info) && info.subsystem == SDL_SYSWM_WAYLAND)
        mark_dead(controller_for(info.info.wl.display));
#else
    (void)host;
#endif
}

void rune_linux_transient_shutdown(void) {
    while (slots) {
        TransientSlot *slot = slots;
        release_slot(slot);
        slots = slot->next;
        free(slot);
    }
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    while (controllers) {
        TransientController *c = controllers;
        if (drain(c)) {
            drop_manager(c, true);
            flush(c);
        }
        controllers = c->next;
        free(c);
    }
#endif
}
#endif

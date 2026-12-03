#if defined(__linux__) && !defined(__ANDROID__)
/* Pre-map transient parent + modal hints (upstream 5c98fb07e: platform/wayland/transient{,/wire}.rs,
 * platform/x11/transient.rs). X11 commits WM_TRANSIENT_FOR (+ _NET_WM_STATE_MODAL) on the still
 * hidden window and syncs before SDL maps it. Wayland imports a foreign xdg_foreign_v2 handle
 * (zxdg_importer_v2 + set_parent_of, then a bounded wl_display.sync to catch an immediate
 * `destroyed`) or parents an in-process toplevel with xdg_toplevel.set_parent, and marks it modal
 * with xdg_wm_dialog_v1, before the window's first buffer commit. */
#include "CRuneLinux.h"
#include <SDL2/SDL_syswm.h>
#include <poll.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <time.h>
#ifdef SDL_VIDEO_DRIVER_X11
#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <X11/Xutil.h>
#endif
#ifdef SDL_VIDEO_DRIVER_WAYLAND
#include <wayland-client.h>
#endif

enum { OutcomeNone = 0, OutcomeApplied = 1, OutcomeParentGone = 2, OutcomeUnsupported = 3 };

/* Per-window attach state, kept until rune_linux_transient_release. */
typedef struct TransientSlot {
    uint32_t window_id;
    int32_t outcome;
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    struct wl_proxy *imported;
    struct wl_proxy *dialog;
    bool destroyed; /* zxdg_imported_v2.destroyed, written on the private queue */
#endif
    struct TransientSlot *next;
} TransientSlot;

static TransientSlot *slots;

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

/* One cached importer / dialog manager per wl_display, on a private queue (never SDL's). */
static struct {
    struct wl_display *display;
    struct wl_event_queue *queue;
    struct wl_proxy *importer;
    struct wl_proxy *wm_dialog;
    bool failed;
} controller;

static void global(void *data, struct wl_registry *registry, uint32_t name, const char *interface, uint32_t version) {
    (void)data;
    if (!version) return;
    if (!controller.importer && strcmp(interface, rune_zxdg_importer_v2_interface.name) == 0)
        controller.importer = wl_registry_bind(registry, name, &rune_zxdg_importer_v2_interface, 1);
    else if (!controller.wm_dialog && strcmp(interface, rune_xdg_wm_dialog_v1_interface.name) == 0)
        controller.wm_dialog = wl_registry_bind(registry, name, &rune_xdg_wm_dialog_v1_interface, 1);
}
static void removed(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data; (void)registry; (void)name;
}

static bool open_controller(struct wl_display *display) {
    if (controller.display == display) return !controller.failed;
    if (controller.display) return false; /* one display per process */
    controller.display = display;
    controller.queue = wl_display_create_queue(display);
    struct wl_display *wrapper = controller.queue ? wl_proxy_create_wrapper(display) : NULL;
    if (!wrapper) { controller.failed = true; return false; }
    wl_proxy_set_queue((struct wl_proxy *)wrapper, controller.queue);
    struct wl_registry *registry = wl_display_get_registry(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    if (!registry) { controller.failed = true; return false; }
    static const struct wl_registry_listener listener = { global, removed };
    wl_registry_add_listener(registry, &listener, NULL);
    wl_display_roundtrip_queue(display, controller.queue);
    wl_registry_destroy(registry);
    return true;
}

static void imported_destroyed(void *data, struct wl_proxy *imported) {
    (void)imported;
    *(bool *)data = true;
}
static void sync_done(void *data, struct wl_callback *callback, uint32_t serial) {
    (void)callback; (void)serial;
    *(bool *)data = true;
}

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

/* SyncResult: 0 done, 1 timed out, 2 failed (bounded wl_display.sync on the private queue). */
static int sync_roundtrip(int timeout_ms) {
    struct wl_display *display = controller.display;
    if (wl_display_get_error(display)) return 2;
    struct wl_display *wrapper = wl_proxy_create_wrapper(display);
    if (!wrapper) return 2;
    wl_proxy_set_queue((struct wl_proxy *)wrapper, controller.queue);
    struct wl_callback *callback = wl_display_sync(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    if (!callback) return 2;
    bool done = false;
    static const struct wl_callback_listener listener = { sync_done };
    wl_callback_add_listener(callback, &listener, &done);
    double deadline = now_ms() + timeout_ms;
    int result = 1;
    for (;;) {
        if (wl_display_dispatch_queue_pending(display, controller.queue) < 0) { result = 2; break; }
        if (done) { result = 0; break; }
        if (wl_display_prepare_read_queue(display, controller.queue) != 0) continue;
        if (wl_display_flush(display) < 0 && errno != EAGAIN) { wl_display_cancel_read(display); result = 2; break; }
        int wait = (int)(deadline - now_ms());
        if (wait <= 0) { wl_display_cancel_read(display); result = 1; break; }
        struct pollfd pfd = { .fd = wl_display_get_fd(display), .events = POLLIN };
        int ready = poll(&pfd, 1, wait);
        if (ready < 0) {
            wl_display_cancel_read(display);
            if (errno == EINTR) continue;
            result = 2; break;
        }
        if (ready == 0) { wl_display_cancel_read(display); result = 1; break; }
        if (wl_display_read_events(display) < 0 && errno != EAGAIN) { result = 2; break; }
    }
    wl_callback_destroy(callback);
    return result;
}

static struct wl_proxy *set_modal(struct wl_proxy *toplevel) {
    if (!controller.wm_dialog || !toplevel) return NULL;
    struct wl_proxy *dialog = wl_proxy_marshal_constructor(controller.wm_dialog, WmDialogGet,
                                                           &rune_xdg_dialog_v1_interface, NULL, toplevel);
    if (dialog) wl_proxy_marshal(dialog, DialogSetModal);
    wl_display_flush(controller.display);
    return dialog;
}

static int32_t wayland_apply(TransientSlot *slot, const SDL_SysWMinfo *info, int32_t kind, const char *handle,
                             const SDL_SysWMinfo *parent_info, bool modal) {
#if SDL_VERSION_ATLEAST(2, 0, 22)
    struct wl_proxy *child_toplevel = (struct wl_proxy *)info->info.wl.xdg_toplevel;
#else
    struct wl_proxy *child_toplevel = NULL;
#endif
    if (!open_controller(info->info.wl.display)) return OutcomeUnsupported;
    if (kind == 1) {
        /* validate_foreign_handle */
        if (!handle || !*handle) return OutcomeParentGone;
        if (!controller.importer) return OutcomeUnsupported;
        slot->destroyed = false;
        struct wl_proxy *imported = wl_proxy_marshal_constructor(controller.importer, ImporterImport,
                                                                 &rune_zxdg_imported_v2_interface, NULL, handle);
        if (!imported) return OutcomeUnsupported;
        static const struct { void (*destroyed)(void *, struct wl_proxy *); } listener = { imported_destroyed };
        wl_proxy_add_listener(imported, (void (**)(void))&listener, &slot->destroyed);
        wl_proxy_marshal(imported, ImportedSetParentOf, info->info.wl.surface);
        int sync = sync_roundtrip(250);
        bool destroyed = slot->destroyed;
        /* classify_foreign_import */
        int32_t outcome = destroyed ? OutcomeParentGone : (sync == 2 ? OutcomeUnsupported : OutcomeApplied);
        if (outcome != OutcomeApplied) {
            wl_proxy_marshal(imported, RequestDestroy);
            wl_proxy_destroy(imported);
            wl_display_flush(controller.display);
            return outcome;
        }
        slot->imported = imported;
        if (modal) slot->dialog = set_modal(child_toplevel);
        return OutcomeApplied;
    }
    if (kind == 3) {
#if SDL_VERSION_ATLEAST(2, 0, 22)
        struct wl_proxy *parent_toplevel = parent_info ? (struct wl_proxy *)parent_info->info.wl.xdg_toplevel : NULL;
#else
        struct wl_proxy *parent_toplevel = NULL;
#endif
        if (!child_toplevel || !parent_toplevel) return OutcomeUnsupported;
        if (child_toplevel == parent_toplevel) return OutcomeParentGone;
        wl_proxy_marshal(child_toplevel, ToplevelSetParent, parent_toplevel);
        if (modal) slot->dialog = set_modal(child_toplevel);
        wl_display_flush(controller.display);
        return OutcomeApplied;
    }
    return OutcomeUnsupported; /* an X11 XID on Wayland */
}
#endif

int32_t rune_linux_transient_attach(RuneLinuxWindow *host, int32_t kind, const char *handle, uint32_t xid,
                                    RuneLinuxWindow *parent, bool modal) {
    SDL_SysWMinfo info;
    if (!native(host, &info)) return OutcomeUnsupported;
    TransientSlot *slot = slot_for(rune_linux_id(host), true);
    if (!slot) return OutcomeUnsupported;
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

void rune_linux_transient_release(RuneLinuxWindow *host) {
    if (!host) return;
    uint32_t id = rune_linux_id(host);
    for (TransientSlot **link = &slots; *link; link = &(*link)->next) {
        TransientSlot *slot = *link;
        if (slot->window_id != id) continue;
        *link = slot->next;
#ifdef SDL_VIDEO_DRIVER_WAYLAND
        /* Dialog first, then the import: both strictly before the window's toplevel and surface. */
        if (slot->dialog) { wl_proxy_marshal(slot->dialog, RequestDestroy); wl_proxy_destroy(slot->dialog); }
        if (slot->imported) { wl_proxy_marshal(slot->imported, RequestDestroy); wl_proxy_destroy(slot->imported); }
        if ((slot->dialog || slot->imported) && controller.display) wl_display_flush(controller.display);
#endif
        free(slot);
        return;
    }
}
#endif

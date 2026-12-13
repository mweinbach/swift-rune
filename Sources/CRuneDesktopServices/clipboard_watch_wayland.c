#if defined(__linux__) && !defined(__ANDROID__)
#include "clipboard_watch_linux.h"
#include <wayland-client.h>
#include <errno.h>
#include <poll.h>
#include <string.h>

/* Generated interfaces are namespaced once in wayland_primary.c. Both
   ext-data-control and wlr-data-control share these wire operations. */
extern const struct wl_interface rune_ext_manager_interface, rune_ext_device_interface;
extern const struct wl_interface rune_wlr_manager_interface, rune_wlr_device_interface;
enum { MANAGER_GET_DEVICE = 1, MANAGER_DESTROY = 2, DEVICE_DESTROY = 1, OFFER_DESTROY = 1 };
enum { DATA_OFFER, SELECTION, FINISHED, PRIMARY_SELECTION };

struct Control {
    RuneClipboardWatch *watch;
    struct wl_display *display;
    struct wl_registry *registry;
    uint32_t ext, wlr, wlr_version;
    struct wl_proxy *manager;
    const struct wl_interface *device_interface;
    GHashTable *seats;
    gboolean ready;
};

struct Seat {
    struct Control *control;
    struct wl_seat *seat;
    struct wl_proxy *device;
    GHashTable *offers;
    gboolean has_offer;
};

static void destroy(struct wl_proxy *proxy, uint32_t request) {
    if (proxy) wl_proxy_marshal_flags(proxy, request, NULL, wl_proxy_get_version(proxy), WL_MARSHAL_FLAG_DESTROY);
}

static void drop_offer(gpointer offer) { destroy(offer, OFFER_DESTROY); }

static void drop_seat(gpointer data) {
    struct Seat *seat = data;
    g_hash_table_unref(seat->offers);
    destroy(seat->device, DEVICE_DESTROY);
    if (wl_seat_get_version(seat->seat) >= WL_SEAT_RELEASE_SINCE_VERSION) wl_seat_release(seat->seat);
    else wl_seat_destroy(seat->seat);
    g_free(seat);
}

static int ignore(const void *impl, void *target, uint32_t opcode,
                  const struct wl_message *message, union wl_argument *args) {
    (void)impl; (void)target; (void)opcode; (void)message; (void)args;
    return 0;
}

static int device_event(const void *impl, void *target, uint32_t opcode,
                        const struct wl_message *message, union wl_argument *args) {
    (void)impl; (void)message;
    struct Seat *seat = wl_proxy_get_user_data(target);
    switch (opcode) {
    case DATA_OFFER: {
        struct wl_proxy *offer = (void *)args[0].o;
        wl_proxy_add_dispatcher(offer, ignore, NULL, NULL);
        g_hash_table_add(seat->offers, offer);
        break;
    }
    case SELECTION:
    case PRIMARY_SELECTION: {
        struct wl_proxy *offer = (void *)args[0].o;
        if (offer) g_hash_table_remove(seat->offers, offer);
        if (opcode == SELECTION) {
            gboolean changed = offer || seat->has_offer;
            seat->has_offer = offer != NULL;
            if (seat->control->ready && changed) rune_clipboard_watch_changed(seat->control->watch);
        }
        break;
    }
    case FINISHED:
        destroy(seat->device, DEVICE_DESTROY);
        seat->device = NULL;
        break;
    }
    return 0;
}

static void attach_device(struct Seat *seat) {
    struct Control *control = seat->control;
    seat->device = wl_proxy_marshal_flags(control->manager, MANAGER_GET_DEVICE,
        control->device_interface, wl_proxy_get_version(control->manager), 0, NULL, seat->seat);
    if (seat->device) wl_proxy_add_dispatcher(seat->device, device_event, NULL, seat);
}

static void global(void *data, struct wl_registry *registry, uint32_t name,
                   const char *interface, uint32_t version) {
    struct Control *control = data;
    if (!strcmp(interface, rune_ext_manager_interface.name)) control->ext = name;
    else if (!strcmp(interface, rune_wlr_manager_interface.name)) {
        control->wlr = name;
        control->wlr_version = MIN(version, 2u);
    } else if (!strcmp(interface, wl_seat_interface.name)) {
        struct wl_seat *proxy = wl_registry_bind(registry, name, &wl_seat_interface, MIN(version, 5u));
        if (!proxy) return;
        wl_proxy_add_dispatcher((struct wl_proxy *)proxy, ignore, NULL, NULL);
        struct Seat *seat = g_new0(struct Seat, 1);
        seat->control = control;
        seat->seat = proxy;
        seat->offers = g_hash_table_new_full(g_direct_hash, g_direct_equal, drop_offer, NULL);
        g_hash_table_insert(control->seats, GUINT_TO_POINTER(name), seat);
        if (control->manager) attach_device(seat);
    }
}

static void remove_global(void *data, struct wl_registry *registry, uint32_t name) {
    (void)registry;
    struct Control *control = data;
    if (name == control->ext) control->ext = 0;
    if (name == control->wlr) control->wlr = 0;
    g_hash_table_remove(control->seats, GUINT_TO_POINTER(name));
}

static const struct wl_registry_listener globals = {global, remove_global};

static void synced(void *data, struct wl_callback *callback, uint32_t serial) {
    (void)callback; (void)serial;
    *(gboolean *)data = TRUE;
}

static const struct wl_callback_listener done = {synced};

/* Roundtrips and the steady-state listener both watch the cancellation fd.
   A compositor that stops responding cannot strand a startup worker. */
static gboolean dispatch(struct Control *control, gboolean roundtrip) {
    struct wl_display *display = control->display;
    RuneClipboardWatch *watch = control->watch;
    gboolean reached = FALSE;
    struct wl_callback *barrier = roundtrip ? wl_display_sync(display) : NULL;
    if (roundtrip && !barrier) return FALSE;
    if (barrier) wl_callback_add_listener(barrier, &done, &reached);
    struct pollfd fds[] = {
        {watch->stop_fd, POLLIN, 0}, {wl_display_get_fd(display), POLLIN, 0}
    };
    while (!reached && !g_atomic_int_get(&watch->stopped)) {
        if (wl_display_dispatch_pending(display) < 0 || reached) break;
        if (wl_display_prepare_read(display) != 0) continue;
        fds[1].events = POLLIN;
        if (wl_display_flush(display) < 0) {
            if (errno == EAGAIN) fds[1].events |= POLLOUT;
            else { wl_display_cancel_read(display); break; }
        }
        int n;
        do { n = poll(fds, 2, -1); } while (n < 0 && errno == EINTR);
        if (n <= 0 || fds[0].revents || (fds[1].revents & (POLLHUP | POLLERR | POLLNVAL))) {
            wl_display_cancel_read(display);
            break;
        }
        if (fds[1].revents & POLLIN) {
            if (wl_display_read_events(display) < 0) break;
        } else wl_display_cancel_read(display);
    }
    if (barrier) wl_callback_destroy(barrier);
    return reached;
}

gboolean rune_clipboard_watch_wayland(RuneClipboardWatch *watch) {
    struct Control control = { .watch = watch, .display = wl_display_connect(NULL) };
    if (!control.display) return FALSE;
    gboolean started = FALSE;
    control.seats = g_hash_table_new_full(g_direct_hash, g_direct_equal, NULL, drop_seat);
    control.registry = wl_display_get_registry(control.display);
    if (!control.registry || wl_registry_add_listener(control.registry, &globals, &control) != 0 ||
        !dispatch(&control, TRUE)) goto cleanup;
    if (control.ext) {
        control.manager = wl_registry_bind(control.registry, control.ext, &rune_ext_manager_interface, 1);
        control.device_interface = &rune_ext_device_interface;
    } else if (control.wlr) {
        control.manager = wl_registry_bind(control.registry, control.wlr, &rune_wlr_manager_interface, control.wlr_version);
        control.device_interface = &rune_wlr_device_interface;
    } else {
        started = rune_clipboard_watch_listening(watch, TRUE);
        goto cleanup;
    }
    if (!control.manager) goto cleanup;
    GHashTableIter iter;
    gpointer value;
    g_hash_table_iter_init(&iter, control.seats);
    while (g_hash_table_iter_next(&iter, NULL, &value)) attach_device(value);
    if (dispatch(&control, TRUE)) {
        control.ready = started = rune_clipboard_watch_listening(watch, FALSE);
        if (started) dispatch(&control, FALSE);
    }
cleanup:
    g_hash_table_unref(control.seats);
    destroy(control.manager, MANAGER_DESTROY);
    if (control.registry) wl_registry_destroy(control.registry);
    wl_display_flush(control.display);
    wl_display_disconnect(control.display);
    return started;
}
#endif

/* A pair of seats on a private Wayland socket, independent of the desktop
   compositor's supported protocols. This exercises real file descriptors,
   source cancellation, per-seat offers, wire versions and teardown. */
#include <glib.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <wayland-server.h>

extern int rune_detached_selection_test(void);
extern const struct wl_interface rune_ext_manager_interface, rune_ext_device_interface;
extern const struct wl_interface rune_ext_source_interface, rune_ext_offer_interface;
extern const struct wl_interface rune_wlr_manager_interface, rune_wlr_device_interface;
extern const struct wl_interface rune_wlr_source_interface, rune_wlr_offer_interface;

struct Protocol {
    const struct wl_interface *manager, *device, *source, *offer;
};
static const struct Protocol ext = {
    &rune_ext_manager_interface, &rune_ext_device_interface,
    &rune_ext_source_interface, &rune_ext_offer_interface
};
static const struct Protocol wlr = {
    &rune_wlr_manager_interface, &rune_wlr_device_interface,
    &rune_wlr_source_interface, &rune_wlr_offer_interface
};

struct Seat {
    struct Source *owner[2];
    GPtrArray *devices;
};
struct Source {
    struct wl_resource *proxy;
    GPtrArray *names;
    struct Seat *seat;
    int selection;
    guint refs;
};
struct Device {
    struct Seat *seat;
    const struct Protocol *protocol;
    struct wl_resource *proxy;
};

static void drop(struct Source *source) {
    if (--source->refs == 0) {
        g_ptr_array_unref(source->names);
        g_free(source);
    }
}

static void drop_resource(struct wl_resource *proxy) {
    struct Source *source = wl_resource_get_user_data(proxy);
    if (source->proxy == proxy) {
        if (source->seat && source->seat->owner[source->selection] == source)
            source->seat->owner[source->selection] = NULL;
        source->proxy = NULL;
    }
    drop(source);
}

static int offer_request(const void *impl, void *target, uint32_t opcode,
                         const struct wl_message *message, union wl_argument *args) {
    (void)impl; (void)message;
    struct Source *source = wl_resource_get_user_data(target);
    if (opcode == 1) wl_resource_destroy(target);
    else {
        if (source->proxy) wl_resource_post_event(source->proxy, 0, args[0].s, args[1].h);
        close(args[1].h);
    }
    return 0;
}

static void send_offer(struct Device *device, int selection) {
    struct Source *source = device->seat->owner[selection];
    struct wl_resource *offer = NULL;
    if (source && source->proxy) {
        struct wl_client *client = wl_resource_get_client(device->proxy);
        offer = wl_resource_create(client, device->protocol->offer, 1, 0);
        g_assert_nonnull(offer);
        ++source->refs;
        wl_resource_set_dispatcher(offer, offer_request, NULL, source, drop_resource);
        wl_resource_post_event(device->proxy, 0, offer);
        for (guint i = 0; i < source->names->len; ++i)
            wl_resource_post_event(offer, 0, (const char *)g_ptr_array_index(source->names, i));
    }
    wl_resource_post_event(device->proxy, selection ? 3 : 1, offer);
}

static void release_device(struct wl_resource *proxy) {
    struct Device *device = wl_resource_get_user_data(proxy);
    g_ptr_array_remove(device->seat->devices, device);
    g_free(device);
}

static int device_request(const void *impl, void *target, uint32_t opcode,
                          const struct wl_message *message, union wl_argument *args) {
    (void)impl; (void)message;
    struct Device *device = wl_resource_get_user_data(target);
    if (opcode == 1) wl_resource_destroy(target);
    else {
        int selection = opcode == 2;
        struct Seat *seat = device->seat;
        struct Source *previous = seat->owner[selection];
        if (previous && previous->proxy) wl_resource_post_event(previous->proxy, 1);
        struct Source *next = args[0].o ? wl_resource_get_user_data((void *)args[0].o) : NULL;
        if (next) {
            g_assert_null(next->seat);
            next->seat = seat;
            next->selection = selection;
        }
        seat->owner[selection] = next;
        for (guint i = 0; i < seat->devices->len; ++i)
            send_offer(g_ptr_array_index(seat->devices, i), selection);
    }
    return 0;
}

static int source_request(const void *impl, void *target, uint32_t opcode,
                          const struct wl_message *message, union wl_argument *args) {
    (void)impl; (void)message;
    struct Source *source = wl_resource_get_user_data(target);
    if (opcode == 1) wl_resource_destroy(target);
    else g_ptr_array_add(source->names, g_strdup(args[0].s));
    return 0;
}

static int manager_request(const void *impl, void *target, uint32_t opcode,
                           const struct wl_message *message, union wl_argument *args) {
    (void)impl; (void)message;
    struct wl_client *client = wl_resource_get_client(target);
    const struct Protocol *protocol = wl_resource_get_user_data(target);
    if (opcode == 0) {
        struct Source *source = g_new0(struct Source, 1);
        source->refs = 1;
        source->proxy = wl_resource_create(client, protocol->source, 1, args[0].n);
        source->names = g_ptr_array_new_with_free_func(g_free);
        wl_resource_set_dispatcher(source->proxy, source_request, NULL, source, drop_resource);
    } else if (opcode == 1) {
        struct Device *device = g_new0(struct Device, 1);
        device->protocol = protocol;
        device->seat = wl_resource_get_user_data((void *)args[1].o);
        device->proxy = wl_resource_create(client, protocol->device, wl_resource_get_version(target), args[0].n);
        g_ptr_array_add(device->seat->devices, device);
        wl_resource_set_dispatcher(device->proxy, device_request, NULL, device, release_device);
        send_offer(device, 0);
        send_offer(device, 1);
    } else wl_resource_destroy(target);
    return 0;
}

static void bind_manager(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
    const struct Protocol *protocol = data;
    struct wl_resource *manager = wl_resource_create(client, protocol->manager, version, id);
    wl_resource_set_dispatcher(manager, manager_request, NULL, data, NULL);
}

static int seat_request(const void *impl, void *target, uint32_t opcode,
                        const struct wl_message *message, union wl_argument *args) {
    (void)impl; (void)message; (void)args;
    g_assert_cmpuint(opcode, ==, 3);
    wl_resource_destroy(target);
    return 0;
}

static void bind_seat(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
    struct wl_resource *seat = wl_resource_create(client, &wl_seat_interface, version, id);
    wl_resource_set_dispatcher(seat, seat_request, NULL, data, NULL);
}

static gpointer run(gpointer display) {
    wl_display_run(display);
    return NULL;
}

int main(int argc, char **argv) {
    g_assert_cmpint(argc, ==, 2);
    struct wl_display *display = wl_display_create();
    g_assert_nonnull(display);
    struct Seat seats[2] = {0};
    for (int i = 0; i < 2; ++i) {
        seats[i].devices = g_ptr_array_new();
        g_assert_nonnull(wl_global_create(display, &wl_seat_interface, 5, &seats[i], bind_seat));
    }
    const struct Protocol *protocol = !strcmp(argv[1], "ext") ? &ext : &wlr;
    g_assert_nonnull(wl_global_create(display, protocol->manager, protocol->manager->version,
                                      (void *)protocol, bind_manager));
    const char *socket = wl_display_add_socket_auto(display);
    g_assert_nonnull(socket);
    unsetenv("DISPLAY");
    unsetenv("WAYLAND_SOCKET");
    setenv("WAYLAND_DISPLAY", socket, 1);
    GThread *server = g_thread_new("rune-compositor", run, display);
    int result = rune_detached_selection_test();
    wl_display_terminate(display);
    g_thread_join(server);
    wl_display_destroy_clients(display);
    wl_display_destroy(display);
    for (int i = 0; i < 2; ++i) {
        g_assert_cmpuint(seats[i].devices->len, ==, 0);
        g_ptr_array_unref(seats[i].devices);
    }
    return result;
}

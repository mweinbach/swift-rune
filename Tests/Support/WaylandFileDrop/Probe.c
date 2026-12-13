// A private protocol peer sends real wl_data_offer requests and file
// descriptors. SDL's surface lookup is the only desktop dependency.
#define _GNU_SOURCE
#include <assert.h>
#include <errno.h>
#include <poll.h>
#include <stdio.h>
#include <sys/socket.h>
#include <unistd.h>
#include <SDL.h>
#include <SDL_syswm.h>
#include <wayland-client.h>
#include <wayland-server-core.h>

static struct wl_display *server, *display;
static struct wl_surface *surface;
static struct wl_registry *registry;
static uint32_t offer_global;
static uint32_t window_id = 19;
static SDL_Window *test_window(uint32_t id) {
    return id == window_id ? (SDL_Window *)&window_id : NULL;
}
static SDL_bool test_info(SDL_Window *window, SDL_SysWMinfo *info) {
    if (window != test_window(window_id)) return SDL_FALSE;
    info->subsystem = SDL_SYSWM_WAYLAND;
    info->info.wl.surface = surface;
    info->info.wl.display = display;
    return SDL_TRUE;
}
static int interrupt_once;
static ssize_t interrupted_read(int fd, void *buf, size_t n) {
    if (interrupt_once) {
        interrupt_once = 0;
        errno = EINTR;
        return -1;
    }
    return read(fd, buf, n);
}
#define SDL_GetWindowFromID test_window
#define SDL_GetWindowWMInfo test_info
#define read interrupted_read
#include "../../../Sources/CRuneDesktopServices/wayland_file_drop.c"
#undef read
#undef SDL_GetWindowWMInfo
#undef SDL_GetWindowFromID

static int writer = -1;
static unsigned accepted, finished, destroyed, actions;
static const char mime[] = "text/uri-list";

static int handle(const void *implementation, void *object, uint32_t opcode,
                  const struct wl_message *message, union wl_argument *args) {
    (void)message;
    assert(implementation == &wl_data_offer_interface);
    switch (opcode) {
    case WL_DATA_OFFER_ACCEPT:
        assert(args[0].u == 51 && !strcmp(args[1].s, mime));
        accepted++;
        break;
    case WL_DATA_OFFER_RECEIVE:
        assert(writer < 0 && !strcmp(args[0].s, mime));
        writer = args[1].h;
        assert(writer >= 0);
        break;
    case WL_DATA_OFFER_SET_ACTIONS:
        assert(args[0].u == 3 && args[1].u == 0);
        actions++;
        break;
    case WL_DATA_OFFER_FINISH:
        finished++;
        break;
    case WL_DATA_OFFER_DESTROY:
        destroyed++;
        wl_resource_destroy(object);
        break;
    default: assert(0);
    }
    return 0;
}
static void bind_resource(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
    struct wl_resource *resource = wl_resource_create(client, data, (int)version, id);
    assert(resource);
    wl_resource_set_dispatcher(resource, handle, data, NULL, NULL);
}
static void advertised(void *context, struct wl_registry *r, uint32_t name,
                       const char *interface, uint32_t version) {
    (void)context;
    if (!strcmp(interface, "wl_data_offer")) {
        assert(version == 3);
        offer_global = name;
    } else if (!strcmp(interface, "wl_surface")) {
        surface = wl_registry_bind(r, name, &wl_surface_interface, 1);
    }
}
static void pump(void) {
    assert(wl_display_flush(display) >= 0);
    assert(wl_event_loop_dispatch(wl_display_get_event_loop(server), 0) >= 0);
    wl_display_flush_clients(server);
    struct pollfd fd = { .fd = wl_display_get_fd(display), .events = POLLIN };
    if (poll(&fd, 1, 0) > 0) assert(wl_display_dispatch(display) >= 0);
}
static void connect_peer(void) {
    int pair[2];
    assert(!socketpair(AF_UNIX, SOCK_STREAM, 0, pair));
    server = wl_display_create();
    assert(server && wl_client_create(server, pair[0]));
    display = wl_display_connect_to_fd(pair[1]);
    assert(display);
    assert(wl_global_create(server, &wl_data_offer_interface, 3, (void *)&wl_data_offer_interface, bind_resource));
    assert(wl_global_create(server, &wl_surface_interface, 1, (void *)&wl_surface_interface, bind_resource));
    registry = wl_display_get_registry(display);
    static const struct wl_registry_listener listener = { .global = advertised };
    assert(!wl_registry_add_listener(registry, &listener, NULL));
    pump();
    assert(surface && offer_global);
}

static struct wl_data_offer *new_proxy(uint32_t version) {
    return wl_registry_bind(registry, offer_global, &wl_data_offer_interface, version);
}
static int enter(struct wl_data_offer *proxy) {
    GPtrArray *types = g_ptr_array_new();
    g_ptr_array_add(types, (void *)mime);
    uint32_t result = rune_wayland_drop_enter(surface, proxy, display, 51, 1, types, 1, 3, 1, 1, 2);
    g_ptr_array_unref(types);
    return result == window_id;
}
static RuneWaylandDropEvent take(RuneWaylandDropKind expected) {
    RuneWaylandDropEvent e;
    assert(rune_wayland_drop_poll(window_id, &e) && e.kind == expected);
    return e;
}
static void start_read(uint32_t offer, uint64_t attempt, size_t limit, uint32_t timeout) {
    rune_wayland_drop_read(window_id, offer, attempt, mime, limit, timeout);
    assert(rune_wayland_drop_pending(window_id));
    rune_wayland_drop_flush(window_id);
    pump();
    assert(writer >= 0);
}
static void end_write(void) { assert(!close(writer)); writer = -1; }

int main(void) {
    assert(SDL_Init(SDL_INIT_EVENTS) == 0);
    connect_peer();
    rune_wayland_drop_register(window_id);
    assert(!rune_wayland_drop_bind(window_id + 1, 1));
    struct wl_data_offer *proxy = new_proxy(3);
    assert(!enter(proxy));
    assert(rune_wayland_drop_bind(window_id, 1) && enter(proxy));
    RuneWaylandDropEvent e = take(RuneDropEnter);
    const uint32_t offer = e.offer;
    const uint64_t token = e.token;
    assert(token && e.version == 3 && e.serial == 51 && e.has_allowed && e.allowed == 3);
    assert(rune_mime_count(e.payload) == 1 && !strcmp(rune_mime_type(e.payload, 0), mime));
    rune_mime_free(e.payload);
    rune_wayland_drop_accept(window_id, offer, 51, mime);
    rune_wayland_drop_actions(window_id, offer, 3, 4);
    rune_wayland_drop_motion(window_id, 12, 23);
    rune_wayland_drop_motion(window_id, 24, 41);
    e = take(RuneDropMotion);
    assert(e.x == 24 && e.y == 41 && e.token == token);
    assert(!rune_wayland_drop_pending(window_id));
    start_read(offer, 100, 32, 60000);
    assert(accepted == 1 && actions == 1);
    interrupt_once = 1;
    assert(!rune_wayland_drop_poll(window_id, &e) && !interrupt_once);
    assert(write(writer, "file://", 7) == 7);
    assert(!rune_wayland_drop_poll(window_id, &e));
    assert(write(writer, "/a\r\n", 4) == 4);
    end_write();
    e = take(RuneDropReadBytes);
    assert(e.attempt == 100 && e.token == token && e.offer == offer);
    size_t count = 0;
    const uint8_t *bytes = rune_mime_bytes(e.payload, 0, &count);
    assert(count == 11 && bytes && !memcmp(bytes, "file:///a\r\n", count));
    rune_mime_free(e.payload);
    start_read(offer, 101, 3, 60000);
    assert(write(writer, "1234", 4) == 4);
    assert(take(RuneDropReadTooLarge).attempt == 101);
    end_write();
    start_read(offer, 102, 100, 0);
    assert(take(RuneDropReadTimeout).attempt == 102);
    end_write();
    start_read(offer, 103, 100, 60000);
    rune_wayland_drop_cancel_read(window_id, 102);
    assert(rune_wayland_drop_pending(window_id));
    rune_wayland_drop_cancel_read(window_id, 103);
    assert(!rune_wayland_drop_pending(window_id));
    end_write();
    rune_wayland_drop_receive(window_id);
    assert(take(RuneDropRelease).offer == offer);
    rune_wayland_drop_finish(window_id, offer);
    rune_wayland_drop_destroy(window_id, offer);
    pump();
    assert(finished == 1 && destroyed == 1);
    assert(enter(new_proxy(2)));
    e = take(RuneDropEnter);
    assert(e.version == 2);
    rune_mime_free(e.payload);
    rune_wayland_drop_actions(window_id, e.offer, 3, 4);
    rune_wayland_drop_finish(window_id, e.offer);
    start_read(e.offer, 104, 100, 60000);
    assert(rune_wayland_drop_bind(window_id, 0));
    assert(!rune_wayland_drop_pending(window_id));
    end_write();
    pump();
    assert(finished == 1 && actions == 1 && destroyed == 2);
    // The shared surface identity remains valid across lazy teardown.
    assert(rune_wayland_window_id(surface) == window_id);
    assert(rune_wayland_drop_bind(window_id, 1) && enter(new_proxy(3)));
    e = take(RuneDropEnter);
    assert(e.token != token);
    rune_mime_free(e.payload);
    start_read(e.offer, 105, 100, 60000);
    rune_wayland_drop_disconnect(display, rune_linux_wayland_bind_display(display));
    end_write();
    take(RuneDropDisconnected);
    assert(!rune_wayland_drop_pending(window_id));
    rune_wayland_drop_unregister(window_id);
    assert(!rune_wayland_window_id(surface) && !rune_wayland_drop_poll(window_id, &e));
    pump();
    assert(destroyed == 3);
    wl_proxy_destroy((struct wl_proxy *)surface);
    wl_registry_destroy(registry);
    rune_linux_wayland_mark_display_dead(display);
    wl_display_disconnect(display);
    wl_display_destroy_clients(server);
    wl_display_destroy(server);
    SDL_Quit();
    puts("Wayland file offers, motion, descriptor transfer, interruption, timeout, cancellation and teardown passed.");
}

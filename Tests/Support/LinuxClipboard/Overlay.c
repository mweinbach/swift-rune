/* Exercise real wl_data_device ownership on a second toolkit display.
   The server runs entirely on a socketpair. No user clipboard is touched. */
#define _GNU_SOURCE
#include "RuneDesktopServices.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input-event-codes.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
#include <wayland-client.h>
#include <wayland-server.h>

#define REQUIRE(cond) do { if (!(cond)) { \
    fprintf(stderr, "overlay selection probe failed at line %d: %s\n", __LINE__, #cond); abort(); \
} } while (0)
static struct {
    struct wl_display *server;
    struct wl_client *client;
    struct wl_resource *surface, *keyboard, *pointer, *device, *source;
    int commands[2], replies[2];
    atomic_int sink;
    atomic_int serial, writes, destroys, releases, accepted, offers, seats, binds;
} s;
static void release_resource(struct wl_client *client, struct wl_resource *resource) {
    wl_resource_destroy(resource);
}
static void destroy_source(struct wl_client *client, struct wl_resource *source) {
    if (source == s.source) s.source = NULL;
    ++s.destroys;
    wl_resource_destroy(source);
}
static void offer(struct wl_client *client, struct wl_resource *source, const char *mime) {
    if (!strcmp(mime, "text/plain")) atomic_fetch_or(&s.offers, 1);
    if (!strcmp(mime, "text/plain;charset=utf-8")) atomic_fetch_or(&s.offers, 2);
    if (!strcmp(mime, "x-kde-passwordManagerHint")) atomic_fetch_or(&s.offers, 4);
}
static const struct wl_data_source_interface source_impl = {
    .offer = offer, .destroy = destroy_source
};
static void create_source(struct wl_client *client, struct wl_resource *manager, uint32_t id) {
    struct wl_resource *resource = wl_resource_create(client, &wl_data_source_interface, 3, id);
    wl_resource_set_implementation(resource, &source_impl, NULL, NULL);
}
static void selection(struct wl_client *client, struct wl_resource *device,
                      struct wl_resource *source, uint32_t serial) {
    /* Race the replacement with cancellation of the superseded source.
       Pointer-only clients receive no keyboard selection offer echo. */
    if (s.source && s.source != source) wl_data_source_send_cancelled(s.source);
    s.source = source;
    s.serial = (int)serial;
    ++s.writes;
}
static void release_device(struct wl_client *client, struct wl_resource *resource) {
    ++s.releases;
    s.device = NULL;
    wl_resource_destroy(resource);
}
static const struct wl_data_device_interface device_impl = {
    .set_selection = selection, .release = release_device
};
static void get_device(struct wl_client *client, struct wl_resource *manager,
                       uint32_t id, struct wl_resource *seat) {
    s.device = wl_resource_create(client, &wl_data_device_interface, 3, id);
    wl_resource_set_implementation(s.device, &device_impl, NULL, NULL);
}
static const struct wl_data_device_manager_interface manager_impl = {
    .create_data_source = create_source, .get_data_device = get_device
};
static void bind_manager(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
    ++s.binds;
    struct wl_resource *resource = wl_resource_create(client, &wl_data_device_manager_interface, version, id);
    wl_resource_set_implementation(resource, &manager_impl, NULL, NULL);
}
/* Test the focused PRIMARY protocol independently of wl_data_device.
   A compositor can advertise one without the other. */
extern const struct wl_interface rune_primary_source_interface;
extern const struct wl_interface rune_primary_manager_interface;
extern const struct wl_interface rune_primary_device_interface;
static const struct {
    void (*set_selection)(struct wl_client *, struct wl_resource *, struct wl_resource *, uint32_t);
    void (*destroy)(struct wl_client *, struct wl_resource *);
} primary_device = {selection, release_device};
static void make_primary_source(struct wl_client *client, struct wl_resource *manager, uint32_t id) {
    struct wl_resource *resource = wl_resource_create(client, &rune_primary_source_interface, 1, id);
    wl_resource_set_implementation(resource, &source_impl, NULL, NULL);
}
static void get_primary_device(struct wl_client *client, struct wl_resource *manager,
                               uint32_t id, struct wl_resource *seat) {
    s.device = wl_resource_create(client, &rune_primary_device_interface, 1, id);
    wl_resource_set_implementation(s.device, &primary_device, NULL, NULL);
}
static const struct {
    void (*create_source)(struct wl_client *, struct wl_resource *, uint32_t);
    void (*get_device)(struct wl_client *, struct wl_resource *, uint32_t, struct wl_resource *);
    void (*destroy)(struct wl_client *, struct wl_resource *);
} primary_manager = {make_primary_source, get_primary_device, release_resource};
static void bind_primary(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
    ++s.binds;
    struct wl_resource *resource = wl_resource_create(client, &rune_primary_manager_interface, 1, id);
    wl_resource_set_implementation(resource, &primary_manager, NULL, NULL);
}
static const struct wl_keyboard_interface keyboard_impl = {.release = release_resource};
static const struct wl_pointer_interface pointer_impl = {.release = release_resource};
static void get_keyboard(struct wl_client *client, struct wl_resource *seat, uint32_t id) {
    s.keyboard = wl_resource_create(client, &wl_keyboard_interface, 5, id);
    wl_resource_set_implementation(s.keyboard, &keyboard_impl, NULL, NULL);
}
static void get_pointer(struct wl_client *client, struct wl_resource *seat, uint32_t id) {
    s.pointer = wl_resource_create(client, &wl_pointer_interface, 5, id);
    wl_resource_set_implementation(s.pointer, &pointer_impl, NULL, NULL);
}
static const struct wl_seat_interface seat_impl = {
    .get_keyboard = get_keyboard, .get_pointer = get_pointer, .release = release_resource
};
static void bind_seat(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
    ++s.seats;
    struct wl_resource *seat = wl_resource_create(client, &wl_seat_interface, version, id);
    wl_resource_set_implementation(seat, &seat_impl, NULL, NULL);
    wl_seat_send_capabilities(seat, WL_SEAT_CAPABILITY_KEYBOARD | WL_SEAT_CAPABILITY_POINTER);
}
static void record_accept(struct wl_client *client, struct wl_resource *resource, uint32_t serial, const char *mime) {
    ++s.accepted;
}
static void actions(struct wl_client *client, struct wl_resource *resource, uint32_t allowed, uint32_t preferred) {
    ++s.accepted;
}
static const struct wl_data_offer_interface offer_impl = {
    .accept = record_accept, .set_actions = actions, .destroy = release_resource
};
static const struct wl_surface_interface surface_impl = {.destroy = release_resource};
static void bind_surface(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
    s.surface = wl_resource_create(client, &wl_surface_interface, version, id);
    wl_resource_set_implementation(s.surface, &surface_impl, NULL, NULL);
}
static int dispatch(int fd, uint32_t mask, void *context) {
    char c;
    REQUIRE(read(fd, &c, 1) == 1);
    switch (c) {
    case 'k': {
        struct wl_array keys;
        wl_array_init(&keys);
        wl_keyboard_send_enter(s.keyboard, 76, s.surface, &keys);
        wl_array_release(&keys);
        wl_keyboard_send_key(s.keyboard, 77, 1, KEY_C, WL_KEYBOARD_KEY_STATE_PRESSED);
        break;
    }
    case 'x': wl_keyboard_send_leave(s.keyboard, 78, s.surface); break;
    case 'p':
        wl_pointer_send_enter(s.pointer, 87, s.surface, 0, 0);
        wl_pointer_send_button(s.pointer, 88, 1, BTN_LEFT, WL_POINTER_BUTTON_STATE_PRESSED);
        break;
    case 'u': wl_pointer_send_button(s.pointer, 89, 1, BTN_LEFT, WL_POINTER_BUTTON_STATE_RELEASED); break;
    case 'l': wl_pointer_send_leave(s.pointer, 90, s.surface); break;
    case 'c': wl_data_source_send_cancelled(s.source); break;
    case 'C': wl_resource_post_event(s.source, 1); break;
    case 'd': {
        struct wl_resource *foreign = wl_resource_create(s.client, &wl_data_offer_interface, 3, 0);
        wl_resource_set_implementation(foreign, &offer_impl, NULL, NULL);
        wl_data_device_send_data_offer(s.device, foreign);
        wl_data_offer_send_offer(foreign, "text/uri-list");
        wl_data_device_send_enter(s.device, 99, s.surface, 0, 0, foreign);
        wl_data_device_send_motion(s.device, 100, 0, 0);
        wl_data_device_send_drop(s.device);
        wl_data_device_send_leave(s.device);
        break;
    }
    case 's':
        REQUIRE(s.source);
        if (!strcmp(wl_resource_get_class(s.source), rune_primary_source_interface.name))
            wl_resource_post_event(s.source, 0, "text/plain", s.sink);
        else wl_data_source_send_send(s.source, "text/plain", s.sink);
        close(s.sink);
        break;
    case 'e': wl_client_destroy(s.client); s.client = NULL; break;
    case 'q': wl_display_terminate(s.server); break;
    default: abort();
    }
    wl_display_flush_clients(s.server);
    REQUIRE(write(s.replies[1], &c, 1) == 1);
    return 0;
}
static void *serve(void *data) { wl_display_run(s.server); return NULL; }
static void command(char value) {
    char received;
    REQUIRE(write(s.commands[1], &value, 1) == 1);
    REQUIRE(read(s.replies[0], &received, 1) == 1 && received == value);
}
static void global(void *data, struct wl_registry *registry, uint32_t id, const char *name, uint32_t version) {
    if (!strcmp(name, "wl_surface"))
        *(struct wl_surface **)data = wl_registry_bind(registry, id, &wl_surface_interface, 1);
}
static void remove_global(void *data, struct wl_registry *registry, uint32_t id) {}
static const struct wl_registry_listener listen_registry = {.global = global, .global_remove = remove_global};

static int thread_count(void) {
    DIR *directory = opendir("/proc/self/task");
    REQUIRE(directory);
    struct dirent *item;
    int count = 0;
    while ((item = readdir(directory))) if (item->d_name[0] != '.') ++count;
    closedir(directory);
    return count;
}
static void send_request(const char *expected) {
    int ends[2];
    REQUIRE(!pipe2(ends, O_CLOEXEC | O_NONBLOCK));
    s.sink = ends[1];
    if (!expected) close(ends[0]);
    command('s');
    REQUIRE(rune_desktop_linux_overlay_pump());
    if (expected) {
        char result[128];
        ssize_t n = read(ends[0], result, sizeof(result));
        REQUIRE(n == (ssize_t)strlen(expected) && !memcmp(result, expected, n));
        REQUIRE(!read(ends[0], result, sizeof(result)));
        close(ends[0]);
    }
}
static void slow_readers(int threads) {
    /* A request arriving beyond the worker cap gets EOF immediately. */
    int readers[8];
    for (int i = 0; i < 9; ++i) {
        int ends[2];
        REQUIRE(!pipe2(ends, O_CLOEXEC | O_NONBLOCK));
        REQUIRE(fcntl(ends[0], F_SETPIPE_SZ, 4096) > 0);
        s.sink = ends[1];
        command('s');
        REQUIRE(rune_desktop_linux_overlay_pump());
        if (i < 8) readers[i] = ends[0];
        else {
            char byte;
            REQUIRE(!read(ends[0], &byte, 1));
            close(ends[0]);
        }
    }
    REQUIRE(thread_count() == threads + 8);
    for (unsigned i = 0; i < 8; ++i) close(readers[i]);
    for (int i = 0; i < 1000 && thread_count() != threads; ++i) usleep(1000);
    REQUIRE(thread_count() == threads);
}
struct PrimaryResult { unsigned reads, lost; };
static void provide_text(void *data, RunePrimaryReply reply, void *output) {
    ++((struct PrimaryResult *)data)->reads;
    const char *text = "hidden selection";
    reply(output, (const uint8_t *)text, strlen(text));
}
static void lost(void *data) { ++((struct PrimaryResult *)data)->lost; }

int main(int argc, char **argv) {
    int primary = argc > 1 && !strcmp(argv[1], "primary");
    int missing = argc > 1 && !strcmp(argv[1], "missing");
    int eof = argc > 1 && !strcmp(argv[1], "eof");
    s.server = wl_display_create();
    REQUIRE(s.server && !pipe2(s.commands, O_CLOEXEC) && !pipe2(s.replies, O_CLOEXEC));
    int sockets[2];
    REQUIRE(!socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, sockets));
    s.client = wl_client_create(s.server, sockets[0]);
    REQUIRE(s.client);
    REQUIRE(wl_global_create(s.server, &wl_seat_interface, 5, NULL, bind_seat));
    REQUIRE(wl_global_create(s.server, &wl_surface_interface, 1, NULL, bind_surface));
    if (primary) REQUIRE(wl_global_create(s.server, &rune_primary_manager_interface, 1, NULL, bind_primary));
    else if (!missing) REQUIRE(wl_global_create(s.server, &wl_data_device_manager_interface, 3, NULL, bind_manager));
    struct wl_event_source *source = wl_event_loop_add_fd(wl_display_get_event_loop(s.server),
        s.commands[0], WL_EVENT_READABLE, dispatch, NULL);
    REQUIRE(source);
    pthread_t server;
    REQUIRE(!pthread_create(&server, NULL, serve, NULL));
    struct wl_display *display = wl_display_connect_to_fd(sockets[1]);
    REQUIRE(display);
    struct wl_surface *surface = NULL;
    struct wl_registry *registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &listen_registry, &surface);
    REQUIRE(wl_display_roundtrip(display) >= 0 && surface);
    int threads = thread_count();
    rune_desktop_linux_overlay_connect(display);
    rune_desktop_linux_overlay_connect(display);
    REQUIRE(wl_display_roundtrip(display) >= 0 && s.seats == 1);
    rune_desktop_linux_overlay_scope(1);
    REQUIRE(!rune_desktop_linux_overlay_pump());
    rune_desktop_linux_overlay_activation_watch(display, surface, 1);
    uint32_t activation = 0;
    REQUIRE(!rune_desktop_linux_overlay_activation_input(display, surface, &activation));
    RuneMimeData *payload = rune_mime_create();
    const char *text = "copied from overlay";
    REQUIRE(rune_mime_add(payload, "text/plain;charset=utf-8", (const uint8_t *)text, strlen(text)));
    REQUIRE(rune_desktop_linux_unfocused_clipboard());
    REQUIRE(rune_clipboard_write(payload, 0) == -1 && !s.writes);
    if (primary) {
        struct PrimaryResult result = {0};
        REQUIRE(!rune_linux_primary_offer(&result, provide_text, lost));
        REQUIRE(!result.reads && !result.lost);
        command('p');
        REQUIRE(rune_linux_primary_offer(&result, provide_text, lost));
        REQUIRE(wl_display_roundtrip(display) >= 0);
        REQUIRE(s.binds == 1 && s.writes == 1 && s.serial == 88 && s.offers == 3);
        command('l');
        rune_desktop_linux_overlay_scope(-1);
        REQUIRE(rune_desktop_linux_overlay_pump());
        REQUIRE(!result.reads && !result.lost);
        send_request("hidden selection");
        send_request("hidden selection");
        REQUIRE(result.reads == 1 && !result.lost);
        REQUIRE(thread_count() == threads);
        command('C');
        REQUIRE(!rune_desktop_linux_overlay_pump());
        REQUIRE(result.lost == 1 && result.reads == 1);
        REQUIRE(wl_display_roundtrip(display) >= 0 && s.destroys == 1);
    } else if (!missing) {
        REQUIRE(s.binds == 1);
        command('k');
        REQUIRE(!rune_desktop_linux_unfocused_clipboard());
        REQUIRE(rune_desktop_linux_overlay_activation_input(display, surface, &activation));
        REQUIRE(activation == 77);
        REQUIRE(!rune_desktop_linux_overlay_activation_input(NULL, surface, &activation));
        REQUIRE(!rune_desktop_linux_overlay_activation_input(display, registry, &activation));
        int64_t first = rune_clipboard_write(payload, 1);
        REQUIRE(first >= 0 && s.writes == 1 && s.serial == 77 && s.offers == 7);
        command('x');
        rune_desktop_linux_overlay_scope(-1);
        REQUIRE(rune_desktop_linux_overlay_pump());
        REQUIRE(first == rune_clipboard_revision());
        REQUIRE(rune_desktop_linux_overlay_activation_input(display, surface, &activation));
        REQUIRE(activation == 77);
        send_request(text);
        send_request(NULL); /* A vanished reader must not terminate the host with SIGPIPE. */
        REQUIRE(thread_count() == threads);
        if (eof) {
            command('e');
            REQUIRE(!rune_desktop_linux_overlay_pump());
            REQUIRE(!rune_clipboard_clear(first));
            REQUIRE(s.destroys == 0 && s.releases == 0);
        } else {
            rune_desktop_linux_overlay_scope(1);
            REQUIRE(rune_desktop_linux_unfocused_clipboard());
            command('p');
            int64_t second = rune_clipboard_write(payload, 0);
            REQUIRE(second > first && s.serial == 88 && s.destroys == 1);
            command('u');
            int64_t third = rune_clipboard_write(payload, 0);
            REQUIRE(third > second && s.serial == 89 && s.destroys == 2);
            REQUIRE(rune_desktop_linux_overlay_activation_input(display, surface, &activation));
            REQUIRE(activation == 88); // Press, not the clipboard release serial.
            rune_desktop_linux_overlay_activation_watch(display, surface, 0);
            REQUIRE(!rune_desktop_linux_overlay_activation_input(display, surface, &activation));
            rune_desktop_linux_overlay_activation_watch(display, surface, 1);
            REQUIRE(!rune_desktop_linux_overlay_activation_input(display, surface, &activation));
            command('l');
            REQUIRE(rune_desktop_linux_unfocused_clipboard());
            REQUIRE(!rune_clipboard_clear(second));
            REQUIRE(rune_clipboard_revision() == third);
            command('d');
            REQUIRE(rune_desktop_linux_overlay_pump());
            send_request(text);
            REQUIRE(wl_display_roundtrip(display) >= 0 && s.accepted == 0);
            command('c');
            REQUIRE(!rune_desktop_linux_overlay_pump());
            REQUIRE(third != rune_clipboard_revision() && !rune_clipboard_clear(third));
            REQUIRE(wl_display_roundtrip(display) >= 0 && s.destroys == 3);
            rune_desktop_linux_overlay_end();
            rune_desktop_linux_overlay_connect(display);
            /* Deliver get_pointer/get_keyboard issued while seat capabilities
               were dispatched on the new queue before injecting a button. */
            REQUIRE(wl_display_roundtrip(display) >= 0 && s.seats == 2);
            rune_desktop_linux_overlay_scope(1);
            command('p');
            int64_t next = rune_clipboard_write(payload, 0);
            REQUIRE(next > third && !rune_clipboard_clear(first));
            REQUIRE(rune_clipboard_revision() == next);
            rune_mime_free(payload);
            payload = rune_mime_create();
            uint8_t large[131072];
            memset(large, 'a', sizeof(large));
            REQUIRE(rune_mime_add(payload, "text/plain;charset=utf-8", large, sizeof(large)));
            REQUIRE(rune_clipboard_write(payload, 0) > next);
            slow_readers(threads);
        }
    }
    rune_mime_free(payload);
    rune_desktop_linux_overlay_end();
    if (!eof) {
        REQUIRE(wl_display_roundtrip(display) >= 0 && s.releases == (missing ? 0 : primary ? 1 : 2));
        wl_surface_destroy(surface);
    } else wl_proxy_destroy((struct wl_proxy *)surface);
    wl_registry_destroy(registry);
    wl_display_disconnect(display);
    command('q');
    pthread_join(server, NULL);
    wl_event_source_remove(source);
    wl_display_destroy_clients(s.server);
    wl_display_destroy(s.server);
    for (int i = 0; i < 2; ++i) { close(s.commands[i]); close(s.replies[i]); }
    printf("Wayland overlay clipboard passed (%s)\n", primary ? "lazy primary" : missing ? "unavailable manager" : eof ? "socket EOF" : "live");
    return 0;
}

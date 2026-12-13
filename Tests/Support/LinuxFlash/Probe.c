// Exercise the real Wayland client on a private display. The server only
// runs when pump() is called, so a blocking roundtrip inside Rune will hang.
#define _POSIX_C_SOURCE 200809L
#include <assert.h>
#include <errno.h>
#include <poll.h>
#include <stdio.h>
#include <sys/socket.h>
#include <unistd.h>
#include <wayland-client.h>
#include <wayland-server-core.h>

static int flush_error;
static int test_flush(struct wl_display *display) {
    if (flush_error) { errno = flush_error; return -1; }
    return wl_display_flush(display);
}
// Borrow a real display, queue, registry, surface and seat. Only the SDL
// lookup is replaced so tests do not require a desktop or a focus change.
#include "../../../Sources/CRuneLinux/LinuxPopupWaylandInternal.h"
static RuneLinuxPopupGroup group;
static SDL_Window *test_window(uint32_t id) {
    return group.id == id ? group.window : NULL;
}
static void *test_group(SDL_Window *window, const char *key) {
    return window == group.window && !strcmp(key, RUNE_WAYLAND_INPUT_GROUP) ? &group : NULL;
}
static SDL_bool test_info(SDL_Window *window, SDL_SysWMinfo *info) {
    if (window != group.window || !group.wl) return SDL_FALSE;
    info->subsystem = SDL_SYSWM_WAYLAND;
    info->info.wl.display = group.wl->display;
    info->info.wl.surface = group.wl->owner;
    return SDL_TRUE;
}
#define SDL_GetWindowFromID test_window
#define SDL_GetWindowData test_group
#define SDL_GetWindowWMInfo test_info
#define wl_display_flush test_flush
#include "../../../Sources/CRuneLinux/WaylandFlash.c"
#include "../../../Sources/CRuneLinux/WaylandActivationToken.c"
#undef SDL_GetWindowFromID
#undef SDL_GetWindowData
#undef SDL_GetWindowWMInfo
#undef wl_display_flush
#include "../../../Sources/CRuneLinux/WaylandSerial.c"

#define xdg_activation_v1_interface rune_xdg_activation_interface
#define xdg_activation_token_v1_interface rune_xdg_activation_token_interface
#include "../../../Sources/CRuneLinux/WaylandActivationProtocol.inc"

static struct wl_display *server, *display;
static struct wl_surface *surface;
static struct wl_compositor *compositor;
static struct wl_seat *seat;
static struct wl_resource *server_seat;
static struct wl_resource *source;
static int binds, requests, commits, activations, destroys;
static int layer_step, window_step;
static struct wl_resource *target;

// The serial state machine has a separate Swift test. Provide its query
// results here, testing the actual lookup and lifetime of the wire objects.
static uint32_t last_destroyed, last_focus_loss;
static bool live_seat;
struct wl_seat *popup_wl_live_seat(RuneLinuxPopupGroup *g, uint32_t name) {
    assert(g->wl->display == display);
    return live_seat && name == 2 ? seat : NULL;
}
void popup_wl_forget_surface(RuneLinuxPopupGroup *g, struct wl_surface *proxy) {
    assert(g->wl->display == display && (proxy == g->wl->owner || proxy == surface));
}
static bool observe(void *context, RuneLinuxSerialEvent event, uint32_t name, uint32_t id,
                    uint32_t value, bool down, RuneLinuxSerialValue *out) {
    assert(!name && !value && !down);
    RuneLinuxSerialValue *latest = context;
    if (event == RuneSerialSurfaceDestroyed) last_destroyed = id;
    if (event == RuneSerialFocusLost) last_focus_loss = id;
    if (event == RuneSerialGrab && id != latest->surface) return false;
    if (!out || !latest->seat) return false;
    *out = *latest;
    if (event == RuneSerialGrab) out->serial--; // Press preceded release.
    return true;
}
static const char *reply = "attention";

static struct wl_resource *make(struct wl_client *client, const struct wl_interface *type, uint32_t id);

static int dispatch(const void *implementation, void *object, uint32_t opcode,
                    const struct wl_message *message, union wl_argument *args) {
    (void)message;
    const struct wl_interface *type = implementation;
    struct wl_resource *resource = object;
    struct wl_client *client = wl_resource_get_client(resource);
    if (type == &wl_compositor_interface) {
        assert(opcode == 0);
        source = make(client, &wl_surface_interface, args[0].n);
    } else if (type == &wl_surface_interface) {
        assert(opcode == 0);
        wl_resource_destroy(resource);
    } else if (type == &rune_xdg_activation_interface) {
        if (opcode == ActivationDestroy) {
            wl_resource_destroy(resource);
        } else if (opcode == ActivationGetToken) {
            ++requests;
            make(client, &rune_xdg_activation_token_interface, args[0].n);
        } else {
            assert(opcode == ActivationActivate);
            assert(!strcmp(args[0].s, "attention") && (void *)args[1].o == (target ? target : source));
            assert(destroys == commits);
            ++activations;
        }
    } else {
        assert(type == &rune_xdg_activation_token_interface);
        if (window_step && opcode == TokenSetSerial) {
            assert(window_step == 1 && args[0].u == 77 && (void *)args[1].o == server_seat);
            window_step = 2;
        } else if (window_step && opcode == TokenSetAppID) {
            assert(window_step == 3 && !strcmp(args[0].s, "dev.rune.host"));
            window_step = 4;
        } else if (layer_step && opcode == TokenSetSerial) {
            assert(layer_step == 1 && args[0].u == UINT32_MAX && (void *)args[1].o == server_seat);
            layer_step = 2;
        } else if (layer_step && opcode == TokenSetAppID) {
            assert(layer_step == 2 && !strcmp(args[0].s, "dev.rune.panel"));
            layer_step = 3;
        } else if (opcode == TokenSetSurface) {
            assert(!layer_step || layer_step == 3);
            if (window_step) {
                assert(window_step == 2);
                window_step = 3;
            }
            void *expected = target && !window_step ? target : source;
            assert(!wl_resource_get_user_data(resource) && (void *)args[0].o == expected);
            wl_resource_set_user_data(resource, expected);
        } else if (opcode == TokenCommit) {
            assert(wl_resource_get_user_data(resource) == (target && !window_step ? target : source));
            ++commits;
            if (reply) wl_resource_post_event(resource, 0, reply);
        } else {
            // No set_serial or set_app_id on attention requests.
            assert(opcode == TokenDestroy);
            wl_resource_destroy(resource);
            ++destroys;
        }
    }
    return 0;
}

static struct wl_resource *make(struct wl_client *client, const struct wl_interface *type, uint32_t id) {
    struct wl_resource *resource = wl_resource_create(client, type, 1, id);
    assert(resource);
    wl_resource_set_dispatcher(resource, dispatch, type, NULL, NULL);
    return resource;
}

static void bind_object(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
    assert(version == 1);
    if (data == &rune_xdg_activation_interface) ++binds;
    struct wl_resource *resource = make(client, data, id);
    if (data == &wl_seat_interface) server_seat = resource;
}

static void compositor_global(void *data, struct wl_registry *registry, uint32_t name,
                              const char *interface, uint32_t version) {
    (void)data; (void)version;
    if (!strcmp(interface, "wl_compositor"))
        compositor = wl_registry_bind(registry, name, &wl_compositor_interface, 1);
    if (!strcmp(interface, "wl_seat"))
        seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
}

static void pump(void) {
    assert(wl_display_flush(display) >= 0);
    assert(wl_event_loop_dispatch(wl_display_get_event_loop(server), 0) >= 0);
    wl_display_flush_clients(server);
    struct pollfd pending = { .fd = wl_display_get_fd(display), .events = POLLIN };
    if (poll(&pending, 1, 0) > 0) {
        assert(wl_display_prepare_read(display) == 0);
        assert(wl_display_read_events(display) == 0);
    }
}

static RuneLinuxFlash *discover(void) {
    RuneLinuxFlash *flash = create_for_surface(display, surface);
    assert(flash && rune_linux_flash_discover(flash));
    assert(rune_linux_flash_poll(flash, NULL) == RuneFlashWaiting);
    pump();
    return flash;
}

static void activation_tests(RuneLinuxFlash *bound) {
    struct wl_resource *first = source;
    struct wl_surface *owner = wl_compositor_create_surface(compositor);
    pump();
    target = source;
    source = first;
    struct PopupWaylandGroup wl = {
        .display = display, .display_generation = rune_linux_wayland_bind_display(display),
        .queue = bound->queue, .registry = bound->registry,
        .owner = owner, .activation_name = bound->activation_name, .ready = true,
    };
    group = (RuneLinuxPopupGroup){
        .window = (SDL_Window *)&group, .id = 9, .wayland = true, .wl = &wl,
    };
    struct PopupWaylandGroup sibling = wl;
    sibling.owner = surface;
    RuneLinuxPopupGroup other = { .wayland = true, .wl = &sibling };
    RuneLinuxSerialValue release = { .seat = 2, .serial = 77, .kind = RunePopupKeyboard,
                                     .surface = popup_wl_id(surface) }, empty = {0};
    live_seat = true;
    rune_linux_popups_serial_observer(&other, &release, observe);
    rune_linux_popups_serial_observer(&group, &empty, observe);
    RuneLinuxPopupInput grab;
    assert(!popup_wl_latest(&group, &grab));
    assert(popup_wl_latest(&other, &grab) && grab.serial == 76 && grab.seat == 2);
    assert(grab.kind == RunePopupKeyboard && grab.generation == 1);
    assert(popup_wl_latest(&other, &grab) && grab.generation == 1);
    uint32_t name, serial, id;
    // A secondary keyboard binding may miss enter. Use SDL's focused
    // surface until its focus loss, then fall back to the requester.
    release.surface = 0;
    rune_linux_popups_focus(&other, true);
    assert(rune_linux_activation_input(9, &name, &serial, &id) && id == popup_wl_id(surface));
    rune_linux_popups_focus(&other, false);
    assert(last_focus_loss == popup_wl_id(surface));
    assert(rune_linux_activation_input(9, &name, &serial, &id) && id == popup_wl_id(owner));
    release.surface = popup_wl_id(surface);
    assert(!rune_linux_activation_input(123, &name, &serial, &id));
    assert(rune_linux_activation_input(9, &name, &serial, &id));
    assert(name == 2 && serial == 77 && id == wl_proxy_get_id((struct wl_proxy *)surface));
    assert(!rune_linux_activation_begin(9, 2, 78, NULL));

    // The key release came from the other surface. The activation
    // request names that surface, but the token targets this toplevel.
    window_step = 1;
    reply = "attention";
    RuneLinuxActivationToken *request = rune_linux_activation_begin(9, 2, 77, "dev.rune.host");
    char *token = NULL;
    assert(request && !rune_linux_activation_token_poll(request, &token));
    pump();
    assert(window_step == 4 && rune_linux_activation_token_poll(request, &token) == 1);
    rune_linux_activation_token_destroy(request);
    assert(!strcmp(token, reply) && rune_linux_activation_send(9, token) == 1);
    rune_linux_activation_token_free_string(token);
    pump();
    assert(activations == 2 && destroys == commits);

    // A link sends serial, surface, commit. Its handler's app ID is unknown.
    window_step = 1;
    reply = "live-kwin-token";
    request = rune_linux_activation_token_request(9, NULL);
    assert(request);
    pump();
    assert(window_step == 3 && rune_linux_activation_token_poll(request, &token) == 1);
    assert(!strcmp(token, reply));
    rune_linux_activation_token_free_string(token);
    rune_linux_activation_token_destroy(request);
    pump();

    // Timeouts and explicit flushes own independent unanswered tokens.
    reply = NULL;
    for (int i = 0; i < 2; ++i) {
        window_step = 1;
        request = rune_linux_activation_token_request(9, NULL);
        assert(request);
        pump();
        assert(window_step == 3 && !rune_linux_activation_token_poll(request, &token));
        rune_linux_activation_token_destroy(request);
        pump();
        assert(destroys == commits);
    }
    // Removal invalidates the serial. A link may still use the toplevel.
    live_seat = false;
    assert(!popup_wl_latest(&other, &grab));
    window_step = 0;
    assert(!rune_linux_activation_input(9, &name, &serial, &id));
    assert(!rune_linux_activation_begin(9, 2, 77, "dev.rune.host"));
    request = rune_linux_activation_token_request(9, NULL);
    assert(request);
    pump();
    assert(!rune_linux_activation_token_poll(request, &token));
    wl.activation_name = 0;
    assert(rune_linux_activation_token_poll(request, &token) == -1);
    rune_linux_activation_token_destroy(request);
    assert(rune_linux_activation_send(9, "expired") == -1);
    assert(!rune_linux_activation_token_request(9, NULL));

    // A first-frame link and explicit activation can wait for discovery.
    // No server dispatch runs during the call to begin the request.
    wl.ready = false;
    assert(rune_linux_activation_send(9, "early") == 0);
    request = rune_linux_activation_token_request(9, NULL);
    assert(request && !rune_linux_activation_token_poll(request, &token));
    pump();
    reply = "on-map";
    assert(!rune_linux_activation_token_poll(request, &token));
    pump();
    assert(rune_linux_activation_token_poll(request, &token) == 1);
    assert(!strcmp(token, reply));
    rune_linux_activation_token_free_string(token);
    rune_linux_activation_token_destroy(request);
    rune_linux_popups_serial_observer(&other, NULL, NULL);
    assert(last_destroyed == popup_wl_id(surface));
    live_seat = true;
    wl.activation_name = bound->activation_name;
    assert(!rune_linux_activation_input(9, &name, &serial, &id));
    rune_linux_popups_serial_observer(&group, NULL, NULL);
    assert(last_destroyed == popup_wl_id(owner) && !sources);
    wl_surface_destroy(owner);
    pump();
    assert(requests == commits && commits == destroys && commits == 13);
    group = (RuneLinuxPopupGroup){0};
    target = NULL;
}

int main(void) {
    alarm(15);
    int pair[2];
    assert(!socketpair(AF_UNIX, SOCK_STREAM, 0, pair));
    server = wl_display_create();
    assert(server && wl_client_create(server, pair[0]));
    display = wl_display_connect_to_fd(pair[1]);
    assert(display);
    assert(wl_global_create(server, &wl_compositor_interface, 1,
                            (void *)&wl_compositor_interface, bind_object));
    assert(wl_global_create(server, &wl_seat_interface, 1,
                            (void *)&wl_seat_interface, bind_object));
    struct wl_registry *registry = wl_display_get_registry(display);
    static const struct wl_registry_listener listener = { .global = compositor_global };
    assert(!wl_registry_add_listener(registry, &listener, NULL));
    pump();
    assert(wl_display_dispatch_pending(display) > 0 && compositor && seat);
    wl_registry_destroy(registry);
    surface = wl_compositor_create_surface(compositor);
    RuneLinuxFlash *f = discover();
    assert(rune_linux_flash_poll(f, NULL) == RuneFlashUnsupported);
    rune_linux_flash_destroy(f);

    struct wl_global *activation = wl_global_create(server, &rune_xdg_activation_interface, 1,
                                                     (void *)&rune_xdg_activation_interface, bind_object);
    assert(activation);
    f = create_for_surface(display, surface);
    assert(rune_linux_flash_discover(f));
    rune_linux_flash_cancel(f); // stale registry events cannot trigger this attempt
    assert(rune_linux_flash_discover(f));
    pump();
    assert(rune_linux_flash_poll(f, NULL) == RuneFlashBound);
    assert(rune_linux_flash_request(f));
    pump();
    const char *value = NULL;
    assert(rune_linux_flash_poll(f, &value) == RuneFlashToken && !strcmp(value, "attention"));
    rune_linux_flash_cancel(f);
    assert(rune_linux_flash_activate(f, "attention"));
    assert(rune_linux_flash_poll(f, NULL) == RuneFlashWaiting);
    pump();
    assert(rune_linux_flash_poll(f, NULL) == RuneFlashSynced);
    assert(binds == 1 && activations == 1);

    // Drop and replace a token before its reply. Only the replacement is visible.
    assert(rune_linux_flash_request(f));
    pump();
    rune_linux_flash_cancel(f);
    reply = "";
    assert(rune_linux_flash_request(f));
    pump();
    assert(rune_linux_flash_poll(f, &value) == RuneFlashToken && value && !*value);
    rune_linux_flash_cancel(f);

    reply = NULL;
    flush_error = EAGAIN;
    assert(rune_linux_flash_request(f));
    assert(rune_linux_flash_poll(f, NULL) == RuneFlashWaiting);
    flush_error = 0;
    pump();
    assert(rune_linux_flash_poll(f, NULL) == RuneFlashWaiting);
    rune_linux_flash_cancel(f);
    flush_error = EPIPE;
    assert(!rune_linux_flash_request(f));
    rune_linux_flash_cancel(f);
    flush_error = 0;
    pump();
    assert(requests == 5 && commits == 5 && destroys == 5 && activations == 1);

    // An application activation is a separate exchange. It may convey the
    // most recent press and a target app ID. No blocking registry roundtrip.
    RuneLinuxFlash *layer = rune_linux_activation_create(display, surface);
    assert(layer && rune_linux_flash_discover(layer));
    assert(rune_linux_flash_poll(layer, NULL) == RuneFlashWaiting);
    pump();
    assert(rune_linux_flash_poll(layer, NULL) == RuneFlashBound);
    layer_step = 1;
    reply = "overlay";
    assert(rune_linux_activation_request(layer, UINT32_MAX, seat, "dev.rune.panel"));
    assert(rune_linux_flash_poll(layer, NULL) == RuneFlashWaiting);
    pump();
    assert(rune_linux_flash_poll(layer, &value) == RuneFlashToken);
    assert(layer_step == 3 && value && !strcmp(value, "overlay"));
    rune_linux_flash_destroy(layer);
    pump();
    assert(requests == 6 && commits == 6 && destroys == 6 && activations == 1);
    layer_step = 0;

    // With an existing layer registry the token commits in this same turn.
    // It receives its reply on a separate queue even after a toolkit unmap.
    layer = rune_linux_activation_create(display, surface);
    assert(layer && rune_linux_activation_bind(layer, f->registry, f->activation_name));
    assert(!rune_linux_activation_bind(layer, f->registry, f->activation_name));
    assert(rune_linux_activation_request(layer, 0, NULL, NULL));
    pump();
    assert(rune_linux_flash_poll(layer, &value) == RuneFlashToken);
    assert(value && !strcmp(value, "overlay"));
    rune_linux_flash_destroy(layer);
    pump();
    assert(requests == 7 && commits == 7 && destroys == 7 && activations == 1);

    activation_tests(f);

    // Removing the bound global permanently disables new requests on this slot.
    wl_global_destroy(activation);
    pump();
    assert(!rune_linux_flash_request(f));
    rune_linux_flash_destroy(f);
    RuneLinuxFlash *late = rune_linux_activation_create(display, surface);
    assert(late);
    wl_seat_destroy(seat);
    wl_surface_destroy(surface);
    wl_compositor_destroy(compositor);
    pump();
    rune_linux_wayland_mark_display_dead(display);
    wl_display_disconnect(display);
    assert(!rune_linux_flash_discover(late));
    rune_linux_flash_destroy(late);
    wl_display_destroy_clients(server);
    wl_display_destroy(server);
    puts("Wayland discovery, flash, focus, links, request order, cancellation and removal passed");
    return 0;
}

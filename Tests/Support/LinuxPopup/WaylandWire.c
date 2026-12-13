/* A private libwayland compositor exercises the shipping popup client over a
 * socketpair. Only SDL's parent lookup and the EGL swap are replaced. */
#define _GNU_SOURCE
#include <assert.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <unistd.h>
#include <wayland-server-core.h>
#include <xkbcommon/xkbcommon.h>
#include "LinuxPopupWaylandInternal.h"

void rune_linux_wake(uint32_t id, uint32_t type) { abort(); }
void rune_linux_video_egl(EGLDisplay display) { abort(); }
static SDL_SysWMinfo parent_window;
static struct wl_surface *swap_target;
static int physical_width, physical_height;
static bool acquire = true;
static struct wl_egl_window *make_drawable(struct wl_surface *surface, int width, int height) {
    physical_width = width;
    physical_height = height;
    return wl_egl_window_create(surface, width, height);
}

#define popup_info(group, result) ((*(result) = parent_window), true)
#define popup_egl(group, platform, connection) true
#define popup_drawable(popup, native) acquire
#define popup_watch(group, fd) ((void)0)
#define SDL_GetWindowSize(window, width, height) ((*(width) = 800), (*(height) = 600))
#define wl_egl_window_create make_drawable
#include "../../../Sources/CRuneLinux/LinuxPopupWayland.c"
#undef wl_egl_window_create
#undef SDL_GetWindowSize
#undef popup_watch
#undef popup_drawable
#undef popup_egl
#undef popup_info

EGLBoolean __wrap_eglSwapBuffers(EGLDisplay display, EGLSurface surface) {
    if (!swap_target) return EGL_FALSE;
    wl_surface_commit(swap_target);
    return EGL_TRUE;
}

typedef struct wl_resource Resource;
enum Command { NoCommand, Pointer, Key, Compose, Release, LoseSeat, RestoreSeat, Outside, Done, Scale, Flood };
typedef struct {
    Resource *surface, *shell, *popup, *fractional, *viewport, *frame;
    unsigned input, commit, frac_drop, vp_drop, pop_drop, shell_drop, surface_drop;
    int scale, width, height;
    bool configured;
} Role;
typedef struct {
    struct wl_display *server;
    Resource *seat, *pointer, *keyboard, *empty;
    Role roles[32];
    int created;
    unsigned sequence, region_created, region_dropped, region_changes;
    unsigned pointer_release, key_release, pointer_open, key_open, acks, geometry;
    atomic_int command;
} Server;
static Server remote;
static RuneLinuxPopupGroup *group;
static pthread_t server_thread;
static const RuneLinuxPopupPlacement placement = {
    .width = 101, .height = 55, .scale = 1.25f, .anchorWidth = 1, .anchorHeight = 1
};

static void keymap(Resource *keyboard) {
    struct xkb_context *ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    assert(ctx);
    struct xkb_rule_names layout = { .layout = "us", .variant = "intl" };
    struct xkb_keymap *map = xkb_keymap_new_from_names(ctx, &layout, XKB_KEYMAP_COMPILE_NO_FLAGS);
    assert(map);
    char *text = xkb_keymap_get_as_string(map, XKB_KEYMAP_FORMAT_TEXT_V1);
    size_t size = strlen(text) + 1;
    int fd = memfd_create("rune-popup-wire", MFD_CLOEXEC);
    assert(fd >= 0 && write(fd, text, size) == (ssize_t)size);
    wl_resource_post_event(keyboard, 0, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, fd, (uint32_t)size);
    close(fd);
    free(text);
    xkb_keymap_unref(map);
    xkb_context_unref(ctx);
}

static void stroke(Resource *keyboard, uint32_t serial, uint32_t key) {
    wl_resource_post_event(keyboard, 3, serial, serial, key, WL_KEYBOARD_KEY_STATE_PRESSED);
    wl_resource_post_event(keyboard, 3, serial + 1, serial + 1, key, WL_KEYBOARD_KEY_STATE_RELEASED);
}

static void input(Server *srv, Role *r, enum Command command) {
    Resource *pointer = srv->pointer, *keyboard = srv->keyboard;
    struct wl_array empty = {0};
    switch (command) {
        case NoCommand: return;
        case Pointer:
            wl_resource_post_event(pointer, 0, 1u, r->surface, wl_fixed_from_int(5), wl_fixed_from_int(10));
            for (int x = 7; x < 207; ++x)
                wl_resource_post_event(pointer, 2, 2u, wl_fixed_from_int(x), wl_fixed_from_int(17));
            wl_resource_post_event(pointer, 3, 88u, 4u, 0x110u, WL_POINTER_BUTTON_STATE_PRESSED);
            wl_resource_post_event(pointer, 6, WL_POINTER_AXIS_SOURCE_WHEEL);
            wl_resource_post_event(pointer, 4, 9u, 0u, wl_fixed_from_int(10));
            wl_resource_post_event(pointer, 8, 0u, 1);
#ifdef WL_POINTER_AXIS_VALUE120_SINCE_VERSION
            if (wl_resource_get_version(pointer) >= 8)
                wl_resource_post_event(pointer, 9, 0u, 120);
#endif
            wl_resource_post_event(pointer, 5);
            wl_resource_post_event(pointer, 6, WL_POINTER_AXIS_SOURCE_FINGER);
            wl_resource_post_event(pointer, 4, 10u, 0u, wl_fixed_from_int(2));
            wl_resource_post_event(pointer, 4, 10u, 1u, wl_fixed_from_double(1.25));
            wl_resource_post_event(pointer, 5);
            wl_resource_post_event(pointer, 6, WL_POINTER_AXIS_SOURCE_FINGER);
            wl_resource_post_event(pointer, 4, 11u, 0u, wl_fixed_from_int(-1));
            wl_resource_post_event(pointer, 5);
            wl_resource_post_event(pointer, 7, 12u, 0u);
            wl_resource_post_event(pointer, 5);
            wl_resource_post_event(pointer, 1, 16u, r->surface);
            break;
        case Release:
            wl_resource_post_event(pointer, 0, 93u, r->surface, wl_fixed_from_int(32), wl_fixed_from_int(14));
            wl_resource_post_event(pointer, 3, 94u, 17u, 0x110u, WL_POINTER_BUTTON_STATE_RELEASED);
            wl_resource_post_event(pointer, 1, 95u, r->surface);
            break;
        case Outside:
            wl_resource_post_event(pointer, 0, 101u, srv->roles[0].surface, 0, 0);
            wl_resource_post_event(pointer, 3, 102u, 20u, 0x110u, WL_POINTER_BUTTON_STATE_PRESSED);
            wl_resource_post_event(pointer, 1, 103u, srv->roles[0].surface);
            break;
        case Key:
            wl_resource_post_event(keyboard, 1, 104u, r->surface, &empty);
            wl_resource_post_event(keyboard, 3, 105u, 21u, 30u, WL_KEYBOARD_KEY_STATE_PRESSED);
            wl_resource_post_event(keyboard, 3, 106u, 22u, 30u, WL_KEYBOARD_KEY_STATE_RELEASED);
            wl_resource_post_event(keyboard, 2, 107u, r->surface);
            break;
        case Compose:
            wl_resource_post_event(keyboard, 1, 110u, r->surface, &empty);
            stroke(keyboard, 111, 40); // dead acute
            stroke(keyboard, 113, 18); // e -> é
            stroke(keyboard, 115, 40);
            stroke(keyboard, 117, 1);  // cancel composition
            stroke(keyboard, 119, 18); // plain e
            stroke(keyboard, 121, 1);  // deliver both edges of the next Escape
            stroke(keyboard, 123, 40);
            wl_resource_post_event(pointer, 0, 125u, r->surface, wl_fixed_from_int(3), wl_fixed_from_int(2));
            wl_resource_post_event(pointer, 3, 126u, 40u, 0x110u, WL_POINTER_BUTTON_STATE_PRESSED);
            wl_resource_post_event(pointer, 3, 127u, 41u, 0x110u, WL_POINTER_BUTTON_STATE_RELEASED);
            wl_resource_post_event(pointer, 1, 128u, r->surface);
            stroke(keyboard, 129, 18); // pointer press cancelled the dead key
            wl_resource_post_event(keyboard, 2, 131u, r->surface);
            break;
        case Flood:
            wl_resource_post_event(keyboard, 1, 200u, r->surface, &empty);
            wl_resource_post_event(keyboard, 3, 201u, 21u, 1u, WL_KEYBOARD_KEY_STATE_PRESSED);
            for (unsigned i = 0; i < 320; ++i)
                wl_resource_post_event(keyboard, 3, 202u + i, 23u + i, 103u, WL_KEYBOARD_KEY_STATE_PRESSED);
            wl_resource_post_event(keyboard, 3, 600u, 390u, 103u, WL_KEYBOARD_KEY_STATE_RELEASED);
            wl_resource_post_event(keyboard, 2, 601u, r->surface);
            break;
        case LoseSeat: wl_resource_post_event(srv->seat, 0, 0u); break;
        case RestoreSeat: wl_resource_post_event(srv->seat, 0, 3u); break;
        case Done: wl_resource_post_event(r->popup, 1); break;
        case Scale: wl_resource_post_event(r->fractional, 0, 175u); break;
    }
}

static int wire(const void *, void *, uint32_t, const struct wl_message *, union wl_argument *);
static Resource *object(Server *srv, struct wl_client *client, const struct wl_interface *iface, int v, uint32_t id) {
    Resource *result = wl_resource_create(client, iface, v < iface->version ? v : iface->version, id);
    assert(result);
    wl_resource_set_dispatcher(result, wire, iface, srv, NULL);
    return result;
}

static Role *role_for(Server *srv, Resource *resource) {
    for (int i = 0; i < srv->created; ++i) {
        Role *r = &srv->roles[i];
        if (resource && (resource == r->surface || resource == r->shell || resource == r->popup ||
                         resource == r->viewport || resource == r->fractional)) return r;
    }
    assert(!"unexpected popup resource");
    return NULL;
}

static int wire(const void *implementation, void *target, uint32_t opcode,
                const struct wl_message *message, union wl_argument *args) {
    const struct wl_interface *iface = implementation;
    Resource *res = target;
    Server *srv = wl_resource_get_user_data(res);
    struct wl_client *client = wl_resource_get_client(res);
    int v = wl_resource_get_version(res);
    unsigned stamp = ++srv->sequence;
    if (!strcmp(message->name, "destroy") || !strcmp(message->name, "release")) {
        if (res == srv->pointer) { srv->pointer = NULL; srv->pointer_release++; }
        else if (res == srv->keyboard) { srv->keyboard = NULL; srv->key_release++; }
        else if (res == srv->empty) { srv->empty = NULL; srv->region_dropped = stamp; }
        else if (iface == &wl_surface_interface) {
            Role *r = role_for(srv, res); r->surface = NULL; r->surface_drop = stamp;
        } else if (iface == &xdg_surface_interface) {
            Role *r = role_for(srv, res); r->shell = NULL; r->shell_drop = stamp;
        } else if (iface == &xdg_popup_interface) {
            Role *r = role_for(srv, res); r->popup = NULL; r->pop_drop = stamp;
        } else if (iface == &wp_viewport_interface) {
            Role *r = role_for(srv, res); r->viewport = NULL; r->vp_drop = stamp;
        } else if (iface == &wp_fractional_scale_v1_interface) {
            Role *r = role_for(srv, res); r->fractional = NULL; r->frac_drop = stamp;
        }
        wl_resource_destroy(res);
        return 0;
    }
    if (iface == &wl_compositor_interface) {
        if (opcode == 0) {
            assert(srv->created < 32);
            srv->roles[srv->created++].surface = object(srv, client, &wl_surface_interface, v, args[0].n);
        } else if (opcode == 1) {
            srv->region_created = stamp;
            srv->empty = object(srv, client, &wl_region_interface, 1, args[0].n);
        }
    } else if (iface == &wl_region_interface) {
        srv->region_changes++;
    } else if (iface == &xdg_wm_base_interface) {
        if (opcode == ShellCreatePositioner) object(srv, client, &xdg_positioner_interface, v, args[0].n);
        else if (opcode == ShellSurface)
            role_for(srv, (Resource *)args[1].o)->shell = object(srv, client, &xdg_surface_interface, v, args[0].n);
    } else if (iface == &wp_viewporter_interface) {
        role_for(srv, (Resource *)args[1].o)->viewport = object(srv, client, &wp_viewport_interface, 1, args[0].n);
    } else if (iface == &wp_fractional_scale_manager_v1_interface) {
        role_for(srv, (Resource *)args[1].o)->fractional = object(srv, client, &wp_fractional_scale_v1_interface, 1, args[0].n);
    } else if (iface == &xdg_popup_interface && opcode == PopupReposition) {
        Role *r = role_for(srv, res);
        wl_resource_post_event(r->popup, 2, args[1].u);
        wl_resource_post_event(r->popup, 0, 21, 35, placement.width, placement.height);
        wl_resource_post_event(r->shell, 0, 70u);
    } else if (iface == &xdg_surface_interface) {
        Role *r = role_for(srv, res);
        if (opcode == SurfacePopup) {
            assert(args[1].o && args[2].o);
            r->popup = object(srv, client, &xdg_popup_interface, v, args[0].n);
        } else if (opcode == SurfaceAck) { assert(args[0].u == 70u); srv->acks++; }
        else if (opcode == SurfaceGeometry) {
            assert(args[2].i == placement.width && args[3].i == placement.height);
            srv->geometry++;
        }
    } else if (iface == &wp_viewport_interface && opcode == ViewportDestination) {
        Role *r = role_for(srv, res);
        r->width = args[0].i;
        r->height = args[1].i;
    } else if (iface == &wl_surface_interface) {
        Role *r = role_for(srv, res);
        if (opcode == WL_SURFACE_SET_INPUT_REGION) {
            assert(srv->empty && srv->empty == (Resource *)args[0].o);
            r->input = stamp;
        } else if (opcode == WL_SURFACE_SET_BUFFER_SCALE) r->scale = args[0].i;
        else if (opcode == WL_SURFACE_FRAME) r->frame = object(srv, client, &wl_callback_interface, 1, args[0].n);
        else if (opcode == WL_SURFACE_COMMIT) {
            if (!r->configured) {
                assert(r->popup && r->shell);
                r->configured = true;
                r->commit = stamp;
                if (r->fractional) wl_resource_post_event(r->fractional, 0, 150u);
                wl_resource_post_event(r->popup, 0, 14, 29, placement.width, placement.height);
                wl_resource_post_event(r->shell, 0, 70u);
            }
            if (r->frame) {
                wl_resource_post_event(r->frame, 0, 100u);
                wl_resource_destroy(r->frame);
                r->frame = NULL;
            }
            input(srv, r, atomic_exchange(&srv->command, NoCommand));
        }
    } else if (iface == &wl_seat_interface) {
        if (opcode == WL_SEAT_GET_POINTER) {
            srv->pointer_open++;
            srv->pointer = object(srv, client, &wl_pointer_interface, v, args[0].n);
        } else if (opcode == WL_SEAT_GET_KEYBOARD) {
            srv->key_open++;
            srv->keyboard = object(srv, client, &wl_keyboard_interface, v, args[0].n);
            keymap(srv->keyboard);
        }
    }
    return 0;
}

static void bind_global(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
    const struct wl_interface *iface = data;
    Resource *resource = object(&remote, client, iface, (int)version, id);
    if (iface == &wl_seat_interface) {
        remote.seat = resource;
        wl_resource_post_event(resource, 0, 3u);
    }
}

static void install(const struct wl_interface *protocol, int version) {
    assert(wl_global_create(remote.server, protocol, SDL_min(version, protocol->version), (void *)protocol, bind_global));
}

static void *serve(void *data) {
    wl_display_run(data);
    return NULL;
}

static void sync_client(void) {
    assert(wl_display_roundtrip_queue(parent_window.info.wl.display, group->wl->queue) >= 0);
}

static void owner_registry(void *data, struct wl_registry *registry, uint32_t id, const char *name, uint32_t version) {
    if (strcmp(name, "wl_compositor")) return;
    struct wl_compositor *compositor = wl_registry_bind(registry, id, &wl_compositor_interface, SDL_min(version, 4));
    parent_window.info.wl.surface = wl_compositor_create_surface(compositor);
    wl_compositor_destroy(compositor);
}
static void owner_removed(void *data, struct wl_registry *registry, uint32_t id) {}

static void start(bool viewport) {
    remote = (Server){0};
    int ends[2];
    assert(!socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, ends));
    remote.server = wl_display_create();
    assert(remote.server && wl_client_create(remote.server, ends[0]));
    install(&wl_compositor_interface, 4);
    install(&xdg_wm_base_interface, 3);
    install(&wl_seat_interface, 8);
    if (viewport) install(&wp_viewporter_interface, 1);
    install(&wp_fractional_scale_manager_v1_interface, 1);
    assert(!pthread_create(&server_thread, NULL, serve, remote.server));

    group = calloc(1, sizeof *group);
    group->wayland = true;
    parent_window.info.wl.display = wl_display_connect_to_fd(ends[1]);
    assert(parent_window.info.wl.display);
    // An independent default-queue owner, just like SDL. Neither seat nor
    // popup dispatch may steal the parent's callback queue.
    static const struct wl_registry_listener listener = { owner_registry, owner_removed };
    struct wl_registry *registry = wl_display_get_registry(parent_window.info.wl.display);
    wl_registry_add_listener(registry, &listener, NULL);
    assert(wl_display_roundtrip(parent_window.info.wl.display) >= 0);
    assert(parent_window.info.wl.surface);
    wl_registry_destroy(registry);
    assert(popup_wl_connect(group, &parent_window));
    sync_client();
    sync_client();
    parent_window.info.wl.xdg_surface = (void *)wl_proxy_marshal_constructor(group->wl->shell, ShellSurface,
        &xdg_surface_interface, NULL, parent_window.info.wl.surface);
    sync_client();
    assert(remote.created == 1 && remote.pointer_open == 0 && remote.key_open == 0);
}

static void finish(void) {
    assert(!group->first);
    if (group->wl->display_dead) {
        wl_proxy_destroy((struct wl_proxy *)parent_window.info.wl.xdg_surface);
        wl_proxy_destroy((struct wl_proxy *)parent_window.info.wl.surface);
    } else {
        release((struct wl_proxy *)parent_window.info.wl.xdg_surface);
        wl_surface_destroy(parent_window.info.wl.surface);
    }
    rune_linux_popups_disconnect(group);
    wl_display_roundtrip(parent_window.info.wl.display);
    rune_linux_wayland_mark_display_dead(parent_window.info.wl.display);
    wl_display_disconnect(parent_window.info.wl.display);
    wl_display_terminate(remote.server);
    assert(!pthread_join(server_thread, NULL));
    wl_display_destroy_clients(remote.server);
    wl_display_destroy(remote.server);
}

static void command(RuneLinuxPopup *popup, enum Command cmd) {
    atomic_store(&remote.command, cmd);
    wl_surface_commit(popup->wl->surface);
    sync_client();
    sync_client();
    assert(atomic_load(&remote.command) == NoCommand);
}

static RuneLinuxPopup *open_popup(RuneLinuxPopup *parent, bool passive) {
    RuneLinuxPopupResult result;
    RuneLinuxPopup *popup = rune_linux_popup_create(group, parent, &placement, passive, NULL, &result);
    assert(popup && result == RunePopupOK);
    assert(popup->configuration.x == 14 && popup->configuration.y == 29);
    assert(popup->configuration.scale == 1.25f && physical_width == 126 && physical_height == 69);
    swap_target = popup->wl->surface;
    assert(rune_linux_popup_present(popup));
    swap_target = NULL;
    assert(rune_linux_popup_waiting(popup));
    assert(!rune_linux_popup_present(popup)); // no second swap until frame.ready
    sync_client();
    assert(!rune_linux_popup_waiting(popup));
    return popup;
}

static RuneLinuxEvent take(RuneLinuxPopup *popup, RuneLinuxEventKind kind) {
    RuneLinuxEvent event;
    assert(rune_linux_popup_next(popup, &event));
    if (event.kind != kind) fprintf(stderr, "expected event %d, got %d\n", (int)kind, (int)event.kind);
    assert(event.kind == kind);
    return event;
}

static void destroyed(Role *r) {
    assert(r->pop_drop > 0 && r->pop_drop < r->shell_drop && r->shell_drop < r->surface_drop);
    if (r->frac_drop || r->vp_drop) assert(r->frac_drop && r->frac_drop < r->vp_drop && r->vp_drop < r->pop_drop);
}

static void verify_input(void) {
    RuneLinuxPopup *root = open_popup(NULL, false);
    assert(remote.pointer_open == 1 && remote.key_open == 1);
    command(root, Pointer);
    assert(take(root, RuneLinuxEnter).x == 5);
    assert(take(root, RuneLinuxMotion).x == 206);
    assert(take(root, RuneLinuxButton).active);
    RuneLinuxEvent ev = take(root, RuneLinuxWheel);
    assert(!ev.active && ev.dy == -1 && ev.code == 0);
    ev = take(root, RuneLinuxWheel);
    assert(ev.active && ev.dy == -24 && ev.dx == -15 && ev.code == 1);
    ev = take(root, RuneLinuxWheel);
    assert(ev.active && ev.dy == 12 && ev.code == 0);
    ev = take(root, RuneLinuxWheel);
    assert(ev.active && !ev.dy && !ev.dx && ev.code == 2);
    take(root, RuneLinuxLeave);
    assert(!root->count);
    RuneLinuxPopup *child = open_popup(root, false);
    command(child, Release);
    assert(take(child, RuneLinuxEnter).x == 32);
    take(child, RuneLinuxLeave);
    ev = take(root, RuneLinuxButton);
    assert(!ev.active && ev.x == 206 && ev.y == 17);
    command(child, Outside);
    assert(take(child, RuneLinuxButton).code == 0);
    command(child, Key);
    assert(take(child, RuneLinuxFocus).active);
    assert(take(child, RuneLinuxKey).scan == SDL_SCANCODE_A);
    ev = take(child, RuneLinuxText);
    assert(ev.text && !strcmp(ev.text, "a"));
    SDL_free(ev.text);
    assert(!take(child, RuneLinuxKey).active);
    assert(!take(child, RuneLinuxFocus).active);
    command(child, Compose);
    const char *expected[] = { "é", "e", "e" };
    unsigned typed = 0, escapes = 0;
    while (rune_linux_popup_next(child, &ev)) {
        if (ev.kind == RuneLinuxText) {
            assert(typed < 3 && !strcmp(ev.text, expected[typed]));
            ++typed;
        }
        if (ev.kind == RuneLinuxKey && ev.scan == SDL_SCANCODE_ESCAPE) {
            assert(typed == 2 && ev.active == (escapes == 0));
            ++escapes;
        }
        SDL_free(ev.text);
    }
    assert(typed == 3 && escapes == 2);
    command(child, Flood);
    assert(child->count == POPUP_QUEUE_CAPACITY && !child->failed);
    bool escape = false, release_key = false, blur = false;
    while (rune_linux_popup_next(child, &ev)) {
        escape |= ev.kind == RuneLinuxKey && ev.scan == SDL_SCANCODE_ESCAPE;
        release_key |= ev.kind == RuneLinuxKey && !ev.active;
        blur |= ev.kind == RuneLinuxFocus && !ev.active;
        SDL_free(ev.text);
    }
    assert(escape && release_key && blur);
    command(child, LoseSeat);
    assert(remote.key_release == 1 && remote.pointer_release == 1);
    command(child, RestoreSeat);
    assert(remote.key_open == 2 && remote.pointer_open == 2);
    command(child, Done);
    assert(rune_linux_popup_dismissed(child));
    assert(!rune_linux_popup_present(child));
    rune_linux_popup_close(child);
    sync_client();
    assert(remote.key_release == 1 && remote.pointer_release == 1);
    rune_linux_popup_close(root);
    sync_client();
    assert(remote.key_release == 2 && remote.pointer_release == 2);
}

int main(void) {
    alarm(15);
    start(false);
    RuneLinuxPopupResult result;
    assert(!rune_linux_popup_create(group, NULL, &placement, false, NULL, &result));
    assert(result == RunePopupNoScale);
    sync_client();
    assert(remote.created == 1); // no role, grab or empty commit
    RuneLinuxPopupPlacement integral = placement;
    integral.scale = 1;
    RuneLinuxPopup *unscaled = rune_linux_popup_create(group, NULL, &integral, false, NULL, &result);
    assert(unscaled && result == RunePopupOK);
    swap_target = unscaled->wl->surface;
    assert(rune_linux_popup_present(unscaled));
    swap_target = NULL;
    sync_client();
    assert(rune_linux_popup_reposition(unscaled, &placement, 15) == RunePopupNoScale);
    rune_linux_popup_close(unscaled);
    sync_client();
    destroyed(&remote.roles[1]);
    finish();

    start(true);
    acquire = false;
    assert(!rune_linux_popup_create(group, NULL, &placement, false, NULL, &result));
    assert(result == RunePopupNoRenderer);
    sync_client();
    assert(!remote.acks && !remote.geometry);
    destroyed(&remote.roles[1]);
    acquire = true;
    finish();

    start(true);
    RuneLinuxPopup *root = open_popup(NULL, false);
    assert(!rune_linux_popup_present(root)); // failed swap cancels the frame callback
    assert(!rune_linux_popup_waiting(root));
    RuneLinuxPopup *child = open_popup(root, false);
    rune_linux_popup_close(root);
    sync_client();
    assert(!group->first && rune_linux_popup_dismissed(child));
    destroyed(&remote.roles[1]);
    destroyed(&remote.roles[2]);
    assert(remote.roles[2].surface_drop < remote.roles[1].pop_drop);
    rune_linux_popup_close(child); // its Swift handle can still release safely
    finish();

    start(true);
    root = open_popup(NULL, false);
    child = open_popup(root, false);
    unsigned before = remote.sequence;
    popup_wl_abandon(group);
    assert(rune_linux_popup_failed(root) && rune_linux_popup_failed(child));
    assert(!root->wl && !child->wl);
    rune_linux_popup_close(child);
    rune_linux_popup_close(root);
    finish();
    assert(before == remote.sequence); // zero requests, including protocol destructors


    start(true);
    RuneLinuxPopup *tip = open_popup(NULL, true);
    Role *passive = &remote.roles[1];
    assert(remote.region_created && remote.region_created < passive->input &&
           passive->input < remote.region_dropped && remote.region_dropped < passive->commit);
    assert(!remote.region_changes && remote.acks == 1);
    assert(passive->width == 101 && passive->height == 55 && passive->scale == 1);
    command(tip, Scale);
    assert(tip->configuration.scale == 175.f / 120.f);
    integral.scale = 2;
    assert(rune_linux_popup_reposition(tip, &integral, 12) == RunePopupOK);
    sync_client();
    RuneLinuxPopupConfiguration cfg;
    assert(rune_linux_popup_configuration(tip, &cfg));
    assert(cfg.x == 21 && cfg.y == 35 && cfg.token == 12 && cfg.scale == 175.f / 120.f);
    assert(remote.acks == 1 && remote.geometry == 1); // deferred until submission
    swap_target = tip->wl->surface;
    assert(rune_linux_popup_present(tip));
    swap_target = NULL;
    sync_client();
    assert(remote.acks == 2 && remote.geometry == 2 && passive->scale == 1);
    rune_linux_popup_close(tip);
    sync_client();
    destroyed(passive);
    finish();

    start(true);
    verify_input();
    destroyed(&remote.roles[1]);
    destroyed(&remote.roles[2]);
    assert(remote.roles[2].surface_drop < remote.roles[1].pop_drop);
    finish();
    puts("Wayland popup roles, region, fractional scale, pointer capture, scroll framing, XKB, queue priority and seat release passed");
    return 0;
}

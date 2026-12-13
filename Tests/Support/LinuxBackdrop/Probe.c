// A private compositor connected by socketpair. Exercise the real client
// binding without requiring a desktop that happens to advertise blur.
#include "../../../Sources/CRuneLinux/WaylandBackdrop.c"
#include <assert.h>
#include <stdio.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>
#include <wayland-server-core.h>

static unsigned wakes[2];
void rune_linux_wake(uint32_t id, uint32_t wake) {
    assert(id < 2 && wake == 42);
    ++wakes[id];
}

static void redraw_overlay(void *context) {
    unsigned *count = context;
    ++*count;
}

static struct wl_global *ext_global;
static struct wl_resource *manager;
static int ext_binds, kde_binds, regions, additions, applied, destroyed;
static int kde_created, kde_region, kde_committed, kde_unset, kde_released;
static bool disconnected;

static struct wl_resource *make_resource(struct wl_client *client, const struct wl_interface *type, uint32_t id);

static int dispatch(const void *implementation, void *object, uint32_t opcode,
                    const struct wl_message *message, union wl_argument *args) {
    (void)message;
    const struct wl_interface *type = implementation;
    struct wl_resource *resource = object;
    struct wl_client *client = wl_resource_get_client(resource);
    if (type == &wl_compositor_interface) {
        assert(opcode <= 1);
        if (opcode == 1) ++regions;
        make_resource(client, opcode == 0 ? &wl_surface_interface : &wl_region_interface, args[0].n);
    } else if (type == &wl_surface_interface) {
        assert(opcode == 0);
        wl_resource_destroy(resource);
    } else if (type == &wl_region_interface) {
        if (opcode == 0) {
            wl_resource_destroy(resource);
        } else {
            assert(opcode == 1 && args[0].i == 5 && args[1].i == 6 && args[2].i == 7 && args[3].i == 8);
            ++additions;
        }
    } else if (type == &ext_manager) {
        if (opcode == 0) {
            wl_resource_destroy(resource);
        } else {
            assert(opcode == 1 && args[1].o);
            make_resource(client, &ext_surface, args[0].n);
        }
    } else if (type == &ext_surface) {
        if (opcode == 1) {
            assert(args[0].o);
            // The standard protocol still takes priority over KDE with zero capabilities.
            ++applied;
            wl_resource_post_event(manager, 0, 0u);
        } else {
            assert(opcode == 0);
            ++destroyed;
            wl_resource_destroy(resource);
            if (destroyed == 1) wl_resource_post_event(manager, 0, 1u);
            if (destroyed == 2) wl_global_destroy(ext_global);
        }
    } else if (type == &kde_manager) {
        if (opcode == 0) {
            assert(args[1].o);
            ++kde_created;
            make_resource(client, &kde_blur, args[0].n);
        } else {
            assert(opcode == 1 && args[0].o && kde_committed == 2);
            ++kde_unset;
        }
    } else {
        assert(type == &kde_blur);
        if (opcode == 0) {
            assert(kde_region == kde_committed + 1);
            ++kde_committed;
        } else if (opcode == 1) {
            // Null means the whole surface. The next frame uses a shaped region.
            assert((kde_region == 0) == (args[0].o == NULL));
            ++kde_region;
        } else {
            assert(opcode == 2 && kde_unset == 1);
            ++kde_released;
            wl_resource_destroy(resource);
        }
    }
    return 0;
}

static struct wl_resource *make_resource(struct wl_client *client, const struct wl_interface *type, uint32_t id) {
    struct wl_resource *resource = wl_resource_create(client, type, 1, id);
    assert(resource);
    wl_resource_set_dispatcher(resource, dispatch, type, NULL, NULL);
    return resource;
}

static void bind_object(struct wl_client *client, void *interface, uint32_t version, uint32_t id) {
    assert(version == 1);
    struct wl_resource *resource = make_resource(client, interface, id);
    if (interface == &ext_manager) {
        manager = resource;
        ++ext_binds;
        wl_resource_post_event(resource, 0, 1u);
    }
    if (interface == &kde_manager) ++kde_binds;
}

static void on_disconnect(struct wl_listener *listener, void *client) {
    (void)listener;
    (void)client;
    disconnected = true;
}

static void serve(int fd) {
    struct wl_display *display = wl_display_create();
    assert(display);
    struct wl_client *client = wl_client_create(display, fd);
    assert(client);
    struct wl_listener listener = {.notify = on_disconnect};
    wl_client_add_destroy_listener(client, &listener);
    assert(wl_global_create(display, &wl_compositor_interface, 1, (void *)&wl_compositor_interface, bind_object));
    assert(wl_global_create(display, &kde_manager, 1, (void *)&kde_manager, bind_object));
    ext_global = wl_global_create(display, &ext_manager, 1, (void *)&ext_manager, bind_object);
    assert(ext_global);
    while (!disconnected) {
        assert(wl_event_loop_dispatch(wl_display_get_event_loop(display), -1) >= 0);
        wl_display_flush_clients(display);
    }
    assert(ext_binds == 1 && kde_binds == 1 && regions == 2 && additions == 2);
    assert(applied == 1 && destroyed == 2 && kde_created == 1 && kde_released == 1);
    wl_display_destroy(display);
}

static void check_client(int fd) {
    struct wl_display *display = wl_display_connect_to_fd(fd);
    assert(display);
    BackdropGlobals *g = globals_for(display);
    assert(g && g->compositor);
    struct wl_surface *first = wl_compositor_create_surface(g->compositor);
    struct wl_surface *second = wl_compositor_create_surface(g->compositor);
    RuneLinuxBackdrop *a = open_surface(display, first, 0, 42);
    RuneLinuxBackdrop *b = open_surface(display, second, 1, 42);
    assert(a && b && a->globals == b->globals);
    unsigned draw = 0, reopened_draw = 0;
    struct wl_surface *layer = wl_compositor_create_surface(g->compositor);
    assert(!rune_linux_backdrop_open_surface(display, NULL, &draw, redraw_overlay));
    RuneLinuxBackdrop *overlay = rune_linux_backdrop_open_surface(display, layer, &draw, redraw_overlay);
    assert(overlay && overlay->globals == a->globals && overlay->surface == layer);
    assert(rune_linux_backdrop_protocol(a) == 2 && !rune_linux_backdrop_kde_create(a));
    assert(rune_linux_backdrop_ext_create(a));
    assert(!rune_linux_backdrop_ext_create(a));
    struct wl_region *region = rune_linux_backdrop_region(a);
    rune_linux_backdrop_add(region, 5, 6, 7, 8);
    rune_linux_backdrop_add(region, 0, 0, 0, 10);
    rune_linux_backdrop_ext_set(a, region);
    rune_linux_backdrop_release_region(region);
    assert(wl_display_roundtrip(display) >= 0);
    assert(rune_linux_backdrop_protocol(a) == 1 && !rune_linux_backdrop_kde_create(b));
    assert(wakes[0] == 1 && wakes[1] == 1);
    assert(draw == 1 && rune_linux_backdrop_protocol(overlay) == 1);
    // Unmap the layer before the next capability change. Remapping must bind
    // the new surface while sharing the display's existing registry watch.
    rune_linux_backdrop_close(overlay);
    wl_surface_destroy(layer);
    layer = wl_compositor_create_surface(g->compositor);
    overlay = rune_linux_backdrop_open_surface(display, layer, &reopened_draw, redraw_overlay);
    assert(overlay && overlay->globals == a->globals && overlay->surface == layer);
    rune_linux_backdrop_ext_destroy(a);
    assert(wl_display_roundtrip(display) >= 0);
    assert(rune_linux_backdrop_protocol(b) == 2 && rune_linux_backdrop_ext_create(b));
    rune_linux_backdrop_close(b);
    wl_surface_destroy(second);
    assert(wl_display_roundtrip(display) >= 0);
    assert(wakes[0] == 3 && wakes[1] == 2);
    assert(draw == 1 && reopened_draw == 2 && rune_linux_backdrop_protocol(overlay) == 3);
    rune_linux_backdrop_close(overlay);
    wl_surface_destroy(layer);
    assert(rune_linux_backdrop_protocol(a) == 3 && rune_linux_backdrop_kde_create(a));
    rune_linux_backdrop_kde_set(a, NULL);
    rune_linux_backdrop_kde_commit(a);
    region = rune_linux_backdrop_region(a);
    rune_linux_backdrop_add(region, 5, 6, 7, 8);
    rune_linux_backdrop_kde_set(a, region);
    rune_linux_backdrop_kde_commit(a);
    rune_linux_backdrop_release_region(region);
    rune_linux_backdrop_close(a);
    assert(displays == g && !g->windows);
    // Even with no ordinary window, a hidden panel keeps exactly one
    // registry watch. No closed panel callback may be reached.
    struct wl_registry *registry = g->registry;
    for (int i = 0; i < 16; ++i) {
        overlay = rune_linux_backdrop_open_surface(display, first, &draw, redraw_overlay);
        assert(overlay && overlay->globals == g && overlay->globals->registry == registry);
        assert(rune_linux_backdrop_protocol(overlay) == 3);
        rune_linux_backdrop_close(overlay);
        assert(!g->windows);
    }
    assert(draw == 1 && reopened_draw == 2);
    rune_linux_backdrop_end_overlays(NULL);
    assert(!displays);
    wl_surface_destroy(first);
    assert(wl_display_roundtrip(display) >= 0);
    rune_linux_wayland_mark_display_dead(display);
    wl_display_disconnect(display);
}

int main(void) {
    int pair[2];
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, pair) == 0);
    pid_t pid = fork();
    assert(pid >= 0);
    alarm(20);
    if (!pid) {
        close(pair[0]);
        serve(pair[1]);
        return 0;
    }
    close(pair[1]);
    check_client(pair[0]);
    int status;
    assert(waitpid(pid, &status, 0) == pid && WIFEXITED(status) && WEXITSTATUS(status) == 0);
    puts("Wayland blur protocols, shared globals, capability wakes and teardown passed");
    return 0;
}

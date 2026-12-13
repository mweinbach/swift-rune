// In-process compositor. Exercise both versions of KDE's appmenu.xml over
// a real Wayland socket without requiring a running Wayland desktop.
#include "LinuxMenuInternal.h"
#include <assert.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>
#include <sys/socket.h>
#include <wayland-client.h>
#include <wayland-server.h>

static const struct wl_message item_requests[] = {
    {"set_address", "ss", NULL}, {"release", "", NULL}
};
static const struct wl_interface item_interface = {
    "org_kde_kwin_appmenu", 2, 2, item_requests, 0, NULL
};
static const struct wl_interface *create_types[] = {&item_interface, &wl_surface_interface};
static const struct wl_message manager_requests[] = {
    {"create", "no", create_types}, {"release", "2", NULL}
};
static const struct wl_interface manager_interface = {
    "org_kde_kwin_appmenu_manager", 2, 2, manager_requests, 0, NULL
};

typedef struct {
    struct wl_display *server;
    atomic_bool stop;
    struct wl_global *manager;
    atomic_int change;
    atomic_int bindings, creates, addresses, releases, manager_releases;
} Compositor;

static void bind_manager(struct wl_client *, void *, uint32_t, uint32_t);

static void *run_compositor(void *data) {
    Compositor *c = data;
    struct wl_event_loop *loop = wl_display_get_event_loop(c->server);
    while (!c->stop) {
        assert(wl_event_loop_dispatch(loop, 10) >= 0);
        if (c->change == 1) {
            wl_global_destroy(c->manager);
            c->manager = NULL;
            c->change = 0;
        } else if (c->change == 2) {
            c->manager = wl_global_create(c->server, &manager_interface, 2, c, bind_manager);
            assert(c->manager);
            c->change = 0;
        }
        wl_display_flush_clients(c->server);
    }
    return NULL;
}

static void set_address(struct wl_client *client, struct wl_resource *item, const char *service, const char *path) {
    (void)client;
    Compositor *c = wl_resource_get_user_data(item);
    assert(!strcmp(service, ":1.12") || !strcmp(service, ":1.13"));
    assert(!strcmp(path, "/MenuBar/1") || !strcmp(path, "/MenuBar/2"));
    ++c->addresses;
}

static void release_item(struct wl_client *client, struct wl_resource *item) {
    (void)client;
    Compositor *c = wl_resource_get_user_data(item);
    ++c->releases;
    wl_resource_destroy(item);
}

static void create_item(struct wl_client *client, struct wl_resource *manager,
                        uint32_t id, struct wl_resource *surface) {
    assert(surface);
    Compositor *c = wl_resource_get_user_data(manager);
    static const struct {
        void (*set)(struct wl_client *, struct wl_resource *, const char *, const char *);
        void (*release)(struct wl_client *, struct wl_resource *);
    } methods = {set_address, release_item};
    struct wl_resource *item = wl_resource_create(client, &item_interface, wl_resource_get_version(manager), id);
    assert(item);
    wl_resource_set_implementation(item, &methods, c, NULL);
    ++c->creates;
}

static void release_manager(struct wl_client *client, struct wl_resource *manager) {
    (void)client;
    assert(wl_resource_get_version(manager) >= 2);
    Compositor *c = wl_resource_get_user_data(manager);
    ++c->manager_releases;
    wl_resource_destroy(manager);
}

static void bind_manager(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
    static const struct {
        void (*create)(struct wl_client *, struct wl_resource *, uint32_t, struct wl_resource *);
        void (*release)(struct wl_client *, struct wl_resource *);
    } methods = {create_item, release_manager};
    Compositor *c = data;
    ++c->bindings;
    struct wl_resource *manager = wl_resource_create(client, &manager_interface, version, id);
    assert(manager);
    wl_resource_set_implementation(manager, &methods, c, NULL);
}

static void destroy_surface(struct wl_client *client, struct wl_resource *surface) {
    (void)client;
    wl_resource_destroy(surface);
}

static void create_surface(struct wl_client *client, struct wl_resource *comp, uint32_t id) {
    static const struct wl_surface_interface methods = {.destroy = destroy_surface};
    struct wl_resource *surface = wl_resource_create(client, &wl_surface_interface, 1, id);
    assert(surface);
    wl_resource_set_implementation(surface, &methods, wl_resource_get_user_data(comp), NULL);
}

static void bind_compositor(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
    static const struct wl_compositor_interface methods = {.create_surface = create_surface};
    struct wl_resource *comp = wl_resource_create(client, &wl_compositor_interface, version, id);
    assert(comp);
    wl_resource_set_implementation(comp, &methods, data, NULL);
}

static void announced(void *data, struct wl_registry *registry, uint32_t name, const char *iface, uint32_t version) {
    (void)version;
    if (!strcmp(iface, "wl_compositor"))
        *(struct wl_compositor **)data = wl_registry_bind(registry, name, &wl_compositor_interface, 1);
}

static void withdrawn(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data; (void)registry; (void)name;
}

static void check(unsigned version, bool disconnect) {
    int sockets[2];
    assert(!socketpair(AF_UNIX, SOCK_STREAM, 0, sockets));
    Compositor c = {.server = wl_display_create()};
    assert(c.server && wl_client_create(c.server, sockets[0]));
    assert(wl_global_create(c.server, &wl_compositor_interface, 1, &c, bind_compositor));
    if (version) {
        c.manager = wl_global_create(c.server, &manager_interface, version, &c, bind_manager);
        assert(c.manager);
    }
    pthread_t thread;
    assert(!pthread_create(&thread, NULL, run_compositor, &c));
    struct wl_display *client = wl_display_connect_to_fd(sockets[1]);
    assert(client && rune_linux_wayland_mark_display_live(client));
    static const struct wl_registry_listener listener = {announced, withdrawn};
    struct wl_registry *registry = wl_display_get_registry(client);
    struct wl_compositor *compositor = NULL;
    assert(!wl_registry_add_listener(registry, &listener, &compositor));
    assert(wl_display_roundtrip(client) >= 0 && compositor);
    struct wl_surface *first = wl_compositor_create_surface(compositor);
    struct wl_surface *second = wl_compositor_create_surface(compositor);
    RuneMenuTarget *a = rune_menu_target_create((RuneLinuxNativeHandles){.display = client, .surface = first});
    RuneMenuTarget *b = rune_menu_target_create((RuneLinuxNativeHandles){.display = client, .surface = second});
    if (version) {
        assert(a && b);
        assert(!rune_menu_target_set(a, "", "/MenuBar/1"));
        assert(!rune_menu_target_set(a, ":1.12", ""));
        assert(rune_menu_target_set(a, ":1.12", "/MenuBar/1"));
        assert(rune_menu_target_set(a, ":1.12", "/MenuBar/1"));
        assert(rune_menu_target_set(a, ":1.13", "/MenuBar/1"));
        assert(rune_menu_target_set(b, ":1.12", "/MenuBar/2"));
        assert(wl_display_roundtrip(client) >= 0);
        assert(c.bindings == 1 && c.creates == 2 && c.addresses == 3);
        rune_menu_target_clear(a);
        rune_menu_target_clear(a);
        assert(rune_menu_target_set(a, ":1.12", "/MenuBar/1"));
        rune_menu_target_destroy(a);
        assert(wl_display_roundtrip(client) >= 0);
        assert(c.creates == 3 && c.releases == 2 && !c.manager_releases);
        if (disconnect) {
            // A new generation at the same address must not revive old proxies.
            rune_linux_wayland_mark_display_dead(client);
            assert(!rune_menu_target_set(b, ":1.12", "/MenuBar/2"));
            assert(rune_linux_wayland_mark_display_live(client));
            assert(!rune_menu_target_set(b, ":1.13", "/MenuBar/2"));
        }
        bool replace = version == 2 && !disconnect;
        if (replace) {
            c.change = 1;
            while (c.change) g_usleep(500);
            assert(wl_display_roundtrip(client) >= 0);
            assert(!rune_menu_target_set(b, ":1.12", "/MenuBar/2"));
            c.change = 2;
            while (c.change) g_usleep(500);
            assert(wl_display_roundtrip(client) >= 0);
            assert(rune_menu_target_set(b, ":1.12", "/MenuBar/2"));
        }
        rune_menu_target_destroy(b);
        assert(wl_display_roundtrip(client) >= 0);
        assert(c.addresses == 4 + replace && c.releases == (disconnect ? 2 : 3 + replace));
        assert(c.manager_releases == (replace ? 2 : 0));
    } else {
        assert(!a && !b);
        assert(!c.bindings && !c.creates && !c.addresses);
    }
    wl_surface_destroy(first);
    wl_surface_destroy(second);
    wl_compositor_destroy(compositor);
    wl_registry_destroy(registry);
    assert(wl_display_roundtrip(client) >= 0);
    rune_linux_wayland_mark_display_dead(client);
    c.stop = true;
    pthread_join(thread, NULL);
    wl_display_disconnect(client);
    wl_display_destroy_clients(c.server);
    wl_display_destroy(c.server);
}

int main(void) {
    check(0, false);
    check(1, false);
    check(2, false);
    check(2, true);
    g_print("Wayland AppMenu v1/v2, absent manager, sharing and disconnect checks passed\n");
    return 0;
}

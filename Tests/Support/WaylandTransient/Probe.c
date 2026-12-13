// The only simulated boundary is the SDL lookup of a native window.
// Clients send xdg-foreign and xdg-dialog requests to a private socketpair.
#define _GNU_SOURCE
#include <assert.h>
#include <stdio.h>
#include <pthread.h>
#include <stdatomic.h>
#include <sys/socket.h>
#include <unistd.h>
#include <SDL.h>
#include <SDL_syswm.h>
#include <wayland-client.h>
#include <wayland-server-core.h>
#include "CRuneLinux.h"

struct RuneLinuxWindow { uint32_t id; SDL_SysWMinfo native; };
static RuneLinuxWindow windows[16];
uint32_t rune_linux_id(RuneLinuxWindow *window) { return window->id; }
static SDL_Window *test_window(uint32_t id) {
    return (id && id < 16) ? (SDL_Window *)&windows[id] : NULL;
}
static SDL_bool test_info(SDL_Window *window, SDL_SysWMinfo *info) {
    *info = ((RuneLinuxWindow *)window)->native;
    return SDL_TRUE;
}
#define SDL_GetWindowFromID test_window
#define SDL_GetWindowWMInfo test_info
#include "../../../Sources/CRuneLinux/LinuxTransient.c"

static const struct wl_interface toplevel;
static const struct wl_interface *top_args[] = {&toplevel};
static const struct wl_message top_requests[] = {{"destroy", "", NULL}, {"set_parent", "?o", top_args}};
static const struct wl_interface toplevel = {"xdg_toplevel", 1, 2, top_requests, 0, NULL};

struct Fixture;
typedef struct { struct Fixture *fixture; const struct wl_interface *type; } Global;
typedef struct Fixture {
    struct wl_display *server, *client;
    struct wl_registry *registry;
    Global globals[4];
    RuneLinuxWindow *child, *parent;
    pthread_t thread;
    atomic_bool stop;
    atomic_uint count;
    char trace[64];
} Fixture;

static void record(Fixture *f, char op) {
    unsigned at = atomic_load_explicit(&f->count, memory_order_relaxed);
    assert(at < sizeof(f->trace) - 1);
    f->trace[at] = op;
    atomic_store_explicit(&f->count, at + 1, memory_order_release);
}

static struct wl_resource *resource(Fixture *, struct wl_client *, const struct wl_interface *, uint32_t);
static int receive(const void *implementation, void *object, uint32_t opcode,
                   const struct wl_message *message, union wl_argument *args) {
    (void)message;
    Fixture *f = wl_resource_get_user_data(object);
    struct wl_client *client = wl_resource_get_client(object);
    if (implementation == &rune_zxdg_importer_v2_interface && opcode == ImporterImport) {
        struct wl_resource *foreign = resource(f, client, &rune_zxdg_imported_v2_interface, args[0].n);
        record(f, 'I');
        if (!strcmp(args[1].s, "revoked")) wl_resource_post_event(foreign, 0);
        else if (!strcmp(args[1].s, "timeout")) usleep(320000);
        else assert(!strcmp(args[1].s, "portal-token"));
    } else if (implementation == &rune_zxdg_imported_v2_interface && opcode == ImportedSetParentOf) {
        assert(args[0].o);
        record(f, 'P');
    } else if (implementation == &rune_xdg_wm_dialog_v1_interface && opcode == WmDialogGet) {
        assert(args[1].o);
        resource(f, client, &rune_xdg_dialog_v1_interface, args[0].n);
        record(f, 'D');
    } else if (implementation == &rune_xdg_dialog_v1_interface && opcode == DialogSetModal) {
        record(f, 'M');
    } else if (implementation == &toplevel && opcode == ToplevelSetParent) {
        assert(args[0].o && (void *)args[0].o != object);
        record(f, 'T');
    } else {
        assert(opcode == RequestDestroy);
        if (implementation == &rune_xdg_dialog_v1_interface) record(f, 'd');
        else if (implementation == &rune_zxdg_imported_v2_interface) record(f, 'i');
        else if (implementation == &rune_xdg_wm_dialog_v1_interface) record(f, 'm');
        else if (implementation == &rune_zxdg_importer_v2_interface) record(f, 'x');
        else assert(false);
        wl_resource_destroy(object);
    }
    return 0;
}

static struct wl_resource *resource(Fixture *f, struct wl_client *client,
                                    const struct wl_interface *interface, uint32_t id) {
    struct wl_resource *r = wl_resource_create(client, interface, 1, id);
    assert(r);
    wl_resource_set_dispatcher(r, receive, interface, f, NULL);
    return r;
}

static void bind_resource(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
    assert(version == 1);
    Global *g = data;
    resource(g->fixture, client, g->type, id);
}
static void advertised(void *data, struct wl_registry *r, uint32_t name,
                       const char *interface, uint32_t version) {
    Fixture *f = data;
    assert(version == 1);
    if (!strcmp(interface, "wl_surface")) {
        f->child->native.info.wl.surface = wl_registry_bind(r, name, &wl_surface_interface, 1);
    } else if (!strcmp(interface, "xdg_toplevel")) {
        f->child->native.info.wl.xdg_toplevel = wl_registry_bind(r, name, &toplevel, 1);
        f->parent->native.info.wl.xdg_toplevel = wl_registry_bind(r, name, &toplevel, 1);
    }
}

static void *serve(void *context) {
    Fixture *f = context;
    while (!atomic_load(&f->stop)) {
        assert(wl_event_loop_dispatch(wl_display_get_event_loop(f->server), 10) >= 0);
        wl_display_flush_clients(f->server);
    }
    return NULL;
}

static void start(Fixture *f, uint32_t id, bool foreign, bool dialog) {
    int pair[2];
    assert(!socketpair(AF_UNIX, SOCK_STREAM, 0, pair));
    *f = (Fixture){.child = &windows[id], .parent = &windows[id + 1]};
    f->server = wl_display_create();
    assert(f->server && wl_client_create(f->server, pair[0]));
    f->client = wl_display_connect_to_fd(pair[1]);
    assert(f->client);
    assert(rune_linux_wayland_mark_display_live(f->client));
    *f->child = (RuneLinuxWindow){.id = id};
    f->child->native.subsystem = SDL_SYSWM_WAYLAND;
    f->child->native.info.wl.display = f->client;
    *f->parent = *f->child;
    f->parent->id = id + 1;
    const struct wl_interface *types[] = {
        &wl_surface_interface, &toplevel,
        foreign ? &rune_zxdg_importer_v2_interface : NULL,
        dialog ? &rune_xdg_wm_dialog_v1_interface : NULL,
    };
    for (unsigned i = 0; i < 4; ++i) if (types[i]) {
        f->globals[i] = (Global){f, types[i]};
        assert(wl_global_create(f->server, types[i], 1, &f->globals[i], bind_resource));
    }
    assert(!pthread_create(&f->thread, NULL, serve, f));
    f->registry = wl_display_get_registry(f->client);
    static const struct wl_registry_listener host_events = {.global = advertised, .global_remove = removed};
    assert(!wl_registry_add_listener(f->registry, &host_events, f));
    assert(wl_display_roundtrip(f->client) >= 0 && f->child->native.info.wl.surface);
}

static void expect(Fixture *f, const char *operations) {
    assert(wl_display_roundtrip(f->client) >= 0);
    unsigned n = atomic_load_explicit(&f->count, memory_order_acquire);
    if (n == strlen(operations) && !memcmp(f->trace, operations, n)) return;
    fprintf(stderr, "expected %s, received %.*s\n", operations, n, f->trace);
    abort();
}

static void stop(Fixture *f) {
    wl_registry_destroy(f->registry);
    wl_surface_destroy(f->child->native.info.wl.surface);
    wl_proxy_destroy((struct wl_proxy *)f->child->native.info.wl.xdg_toplevel);
    wl_proxy_destroy((struct wl_proxy *)f->parent->native.info.wl.xdg_toplevel);
    atomic_store(&f->stop, true);
    assert(!pthread_join(f->thread, NULL));
    rune_linux_wayland_mark_display_dead(f->client);
    wl_display_disconnect(f->client);
    wl_display_destroy_clients(f->server);
    wl_display_destroy(f->server);
}

static int attach(Fixture *f, const char *handle) {
    return rune_linux_transient_attach(f->child, 1, handle, 0, NULL, true);
}

static void foreign_and_modal(void) {
    Fixture f;
    start(&f, 1, true, true);
    assert(attach(&f, "") == OutcomeParentGone);
    assert(!controllers);
    rune_linux_transient_release(f.child);
    assert(attach(&f, "portal-token") == OutcomeApplied);
    expect(&f, "IPDM");
    assert(attach(&f, "portal-token") == OutcomeApplied);
    rune_linux_transient_release(f.child);
    expect(&f, "IPDMdi");
    assert(attach(&f, "revoked") == OutcomeParentGone);
    rune_linux_transient_release(f.child);
    expect(&f, "IPDMdiIPi");
    assert(attach(&f, "timeout") == OutcomeApplied);
    rune_linux_transient_release(f.child);
    rune_linux_transient_shutdown();
    expect(&f, "IPDMdiIPiIPDMdimx");
    stop(&f);
}

static void independent_displays(void) {
    Fixture a, b;
    start(&a, 1, false, true);
    start(&b, 3, true, false);
    assert(rune_linux_transient_attach(a.child, 3, NULL, 0, a.child, true) == OutcomeParentGone);
    rune_linux_transient_release(a.child);
    assert(rune_linux_transient_attach(a.child, 3, NULL, 0, b.parent, true) == OutcomeUnsupported);
    rune_linux_transient_release(a.child);
    assert(attach(&a, "portal-token") == OutcomeUnsupported);
    rune_linux_transient_release(a.child);
    assert(rune_linux_transient_attach(a.child, 3, NULL, 0, a.parent, true) == OutcomeApplied);
    assert(attach(&b, "portal-token") == OutcomeApplied);
    rune_linux_transient_shutdown();
    expect(&a, "TDMdm");
    expect(&b, "IPix");
    stop(&a);
    stop(&b);
}

static void dead_display(bool disconnect_first) {
    Fixture f;
    start(&f, 1, true, true);
    assert(attach(&f, "portal-token") == OutcomeApplied);
    expect(&f, "IPDM");
    rune_linux_transient_mark_display_dead(f.child);
    assert(controller_for(f.client)->dead);
    expect(&f, "IPDM");
    if (disconnect_first) stop(&f);
    rune_linux_transient_release(f.child);
    if (!disconnect_first) {
        assert(attach(&f, "portal-token") == OutcomeUnsupported);
        expect(&f, "IPDM");
    }
    rune_linux_transient_shutdown();
    assert(!slots && !controllers);
    if (!disconnect_first) {
        expect(&f, "IPDM");
        assert(rune_linux_transient_attach(f.child, 3, NULL, 0, f.parent, false) == OutcomeApplied);
        rune_linux_transient_shutdown();
        expect(&f, "IPDMTmx");
        stop(&f);
    }
}

static void clean_disconnect(void) {
    Fixture f;
    start(&f, 1, true, true);
    assert(attach(&f, "portal-token") == OutcomeApplied);
    expect(&f, "IPDM");
    // No protocol error or transient-specific teardown notification.
    stop(&f);
    rune_linux_transient_release(f.child);
    rune_linux_transient_shutdown();
    assert(!slots && !controllers);
}

int main(void) {
    clean_disconnect();
    foreign_and_modal();
    independent_displays();
    dead_display(false);
    dead_display(true);
    puts("Wayland transient dialogs, live displays, dead guards and reconnect passed");
}

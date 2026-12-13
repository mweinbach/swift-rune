#if defined(__linux__) && !defined(__ANDROID__)
#include "LinuxMenuInternal.h"
#include <stdlib.h>

// One private connection for all live menus. The GLib context, connection,
// registrar and exported objects belong to the worker. The event thread only
// hands off complete snapshots, drains clicks and announces window addresses.
typedef struct {
    GMainContext *context;
    GCancellable *cancel;
    GAsyncQueue *commands;
    unsigned users;
    GDBusConnection *bus;
    GPtrArray *objects;
    bool connecting, registrar;
} MenuSession;

struct RuneLinuxMenu {
    int refs;
    RuneMenuTarget *target;
    uint32_t xid, window, wake;
    char *path, *service;
    GAsyncQueue *actions;
    int flags;
    bool closed;
    MenuSession *session;
    // Worker only
    guint registration;
    RuneMenuObject object;
};

enum { Served = 1, Owned = 2, Disconnected = 4 };
typedef enum { Register, Update, Unregister } Operation;
typedef struct {
    Operation op;
    RuneLinuxMenu *menu;
    RuneLinuxMenuTree *tree;
} Command;

static GMutex lock;
static GCond stopped;
static MenuSession *shared;
static uint64_t next_id;
static unsigned active_workers;

static void menu_unref(RuneLinuxMenu *menu) {
    if (!g_atomic_int_dec_and_test(&menu->refs)) return;
    g_async_queue_unref(menu->actions);
    g_free(menu->path);
    g_free(menu->service);
    g_free(menu);
}

// No Swift code, window pointers or D-Bus calls under the lifetime lock.
static void notify(RuneLinuxMenu *menu, int flags) {
    if (g_atomic_int_get(&menu->flags) == flags) return;
    g_atomic_int_set(&menu->flags, flags);
    g_mutex_lock(&lock);
    if (!menu->closed) rune_linux_wake(menu->window, menu->wake);
    g_mutex_unlock(&lock);
}

void rune_menu_clicked(RuneLinuxMenu *menu, RuneLinuxMenuAction action) {
    g_mutex_lock(&lock);
    if (!menu->closed) {
        RuneLinuxMenuAction *copy = g_new(RuneLinuxMenuAction, 1);
        *copy = action;
        g_async_queue_push(menu->actions, copy);
        rune_linux_wake(menu->window, menu->wake);
    }
    g_mutex_unlock(&lock);
}

bool rune_linux_menu_next(RuneLinuxMenu *menu, RuneLinuxMenuAction *action) {
    RuneLinuxMenuAction *next = g_async_queue_try_pop(menu->actions);
    if (!next) return false;
    *action = *next;
    g_free(next);
    return true;
}

RuneLinuxMenuStatus rune_linux_menu_poll(RuneLinuxMenu *menu) {
    int flags = g_atomic_int_get(&menu->flags);
    bool announced = false;
    if (flags & Served) {
        // Publishing Served also publishes the immutable unique bus name.
        announced = rune_menu_target_set(menu->target, menu->service, menu->path);
    } else if (flags & Disconnected) {
        rune_menu_target_clear(menu->target);
    }
    return (RuneLinuxMenuStatus){(flags & Served) != 0, announced,
                                 (flags & Owned) != 0, (flags & Disconnected) != 0};
}

// Registration complements the KDE window properties on X11. No blocking
// round trip to a possibly suspended or exiting desktop panel.
static void register_x11(MenuSession *session, RuneLinuxMenu *menu, bool add) {
    if (!session->registrar || !menu->xid) return;
    g_dbus_connection_call(session->bus, RUNE_APP_REGISTRAR, RUNE_APP_REGISTRAR_PATH, RUNE_APP_REGISTRAR,
                           add ? "RegisterWindow" : "UnregisterWindow",
                           add ? g_variant_new("(uo)", menu->xid, menu->path) : g_variant_new("(u)", menu->xid),
                           NULL, G_DBUS_CALL_FLAGS_NO_AUTO_START, add ? 5000 : 500, NULL, NULL, NULL);
}

static void registrar_changed(MenuSession *session, bool owned) {
    session->registrar = owned;
    for (guint i = 0; i < session->objects->len; ++i) {
        RuneLinuxMenu *menu = g_ptr_array_index(session->objects, i);
        if (!menu->registration) continue;
        if (owned) register_x11(session, menu, true);
        notify(menu, Served | (owned ? Owned : 0));
    }
}

static void appeared(GDBusConnection *bus, const char *name, const char *owner, void *data) {
    (void)bus; (void)name; (void)owner;
    registrar_changed(data, true);
}

static void vanished(GDBusConnection *bus, const char *name, void *data) {
    (void)bus; (void)name;
    registrar_changed(data, false);
}

static void forget(RuneLinuxMenu *menu) {
    g_mutex_lock(&lock);
    menu->session = NULL;
    g_mutex_unlock(&lock);
    notify(menu, Disconnected);
    rune_menu_tree_free(menu->object.tree);
    menu_unref(menu);
}

static void unpublish(MenuSession *session, RuneLinuxMenu *menu) {
    if (menu->registration) {
        register_x11(session, menu, false);
        g_dbus_connection_unregister_object(session->bus, menu->registration);
    }
    g_ptr_array_remove_fast(session->objects, menu);
    forget(menu);
}

static void drain(MenuSession *session, GDBusInterfaceInfo *interface) {
    Command *cmd;
    while ((cmd = g_async_queue_try_pop(session->commands))) {
        RuneLinuxMenu *menu = cmd->menu;
        if (cmd->op == Register) {
            menu->object = (RuneMenuObject){cmd->tree, menu};
            menu->registration = interface ? g_dbus_connection_register_object(
                session->bus, menu->path, interface, &rune_menu_methods, &menu->object, NULL, NULL) : 0;
            if (menu->registration) {
                menu->service = g_strdup(g_dbus_connection_get_unique_name(session->bus));
                g_ptr_array_add(session->objects, menu);
                register_x11(session, menu, true);
                notify(menu, Served | (session->registrar ? Owned : 0));
            } else {
                notify(menu, Disconnected);
                // Keep the worker reference until Unregister or session exit.
                g_ptr_array_add(session->objects, menu);
            }
        } else if (cmd->op == Update) {
            RuneLinuxMenuTree *previous = menu->object.tree;
            menu->object.tree = cmd->tree;
            if (interface && menu->registration)
                rune_menu_emit_delta(session->bus, menu->path, previous, cmd->tree);
            rune_menu_tree_free(previous);
        } else {
            unpublish(session, menu);
        }
        g_free(cmd);
    }
}

static gboolean cancel_start(void *data) {
    g_cancellable_cancel(data);
    return G_SOURCE_REMOVE;
}

static void connected(GObject *object, GAsyncResult *result, void *data) {
    (void)object;
    MenuSession *session = data;
    session->bus = g_dbus_connection_new_for_address_finish(result, NULL);
    if (session->bus) g_dbus_connection_set_exit_on_close(session->bus, FALSE);
    session->connecting = false;
}

static void connect_bus(MenuSession *session) {
    // Avoid launching a new desktop bus in headless/minimal X sessions.
    const char *address = g_getenv("DBUS_SESSION_BUS_ADDRESS");
    g_autofree char *fallback = NULL;
    if (!address || !*address) {
        const char *runtime = g_getenv("XDG_RUNTIME_DIR");
        if (!runtime || !*runtime) return;
        g_autofree char *path = g_build_filename(runtime, "bus", NULL);
        g_autofree char *escaped = g_dbus_address_escape_value(path);
        fallback = g_strconcat("unix:path=", escaped, NULL);
        address = fallback;
    }
    g_autoptr(GSource) timeout = g_timeout_source_new(5000);
    g_source_set_callback(timeout, cancel_start, session->cancel, NULL);
    g_source_attach(timeout, session->context);
    session->connecting = true;
    g_dbus_connection_new_for_address(address, G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT |
                                    G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION, NULL,
                                    session->cancel, connected, session);
    while (session->connecting) g_main_context_iteration(session->context, TRUE);
    g_source_destroy(timeout);
}

static void flushed(GObject *bus, GAsyncResult *result, void *data) {
    g_dbus_connection_flush_finish(G_DBUS_CONNECTION(bus), result, NULL);
    *(bool *)data = true;
}

// Preserve the last UnregisterWindow before closing the private connection.
// The desktop peer need not reply. This runs entirely on the worker.
static void flush_final(MenuSession *session) {
    if (g_dbus_connection_is_closed(session->bus)) return;
    bool done = false;
    g_autoptr(GCancellable) cancel = g_cancellable_new();
    g_autoptr(GSource) timeout = g_timeout_source_new(250);
    g_source_set_callback(timeout, cancel_start, cancel, NULL);
    g_source_attach(timeout, session->context);
    g_dbus_connection_flush(session->bus, cancel, flushed, &done);
    while (!done) g_main_context_iteration(session->context, TRUE);
    g_source_destroy(timeout);
}

static void session_free(MenuSession *session) {
    g_async_queue_unref(session->commands);
    g_main_context_unref(session->context);
    g_object_unref(session->cancel);
    g_ptr_array_unref(session->objects);
    g_free(session);
}

static void *worker(void *data) {
    MenuSession *session = data;
    g_main_context_push_thread_default(session->context);
    g_autoptr(GDBusNodeInfo) info = g_dbus_node_info_new_for_xml(rune_menu_xml, NULL);
    if (info) connect_bus(session);
    if (session->bus) {
        // GIO subscribes to NameOwnerChanged before the initial owner query.
        guint watch = g_bus_watch_name_on_connection(session->bus, RUNE_APP_REGISTRAR,
            G_BUS_NAME_WATCHER_FLAGS_NONE, appeared, vanished, session, NULL);
        while (!g_cancellable_is_cancelled(session->cancel) && !g_dbus_connection_is_closed(session->bus)) {
            drain(session, info->interfaces[0]);
            if (!g_cancellable_is_cancelled(session->cancel)) g_main_context_iteration(session->context, TRUE);
        }
        g_bus_unwatch_name(watch);
    }

    // No new commands may enter the old queue after this handoff. Clients
    // still alive retain their own reference until they release their target.
    g_mutex_lock(&lock);
    if (shared == session) shared = NULL;
    g_mutex_unlock(&lock);
    drain(session, NULL);
    while (session->objects->len) unpublish(session, g_ptr_array_index(session->objects, 0));
    if (session->bus) {
        flush_final(session);
        g_dbus_connection_close(session->bus, NULL, NULL, NULL);
        g_object_unref(session->bus);
    }
    while (g_main_context_pending(session->context)) g_main_context_iteration(session->context, FALSE);
    g_main_context_pop_thread_default(session->context);
    session_free(session);
    g_mutex_lock(&lock);
    --active_workers;
    g_cond_broadcast(&stopped);
    g_mutex_unlock(&lock);
    return NULL;
}

static MenuSession *start_session(void) {
    MenuSession *session = g_new0(MenuSession, 1);
    session->context = g_main_context_new();
    session->cancel = g_cancellable_new();
    session->commands = g_async_queue_new();
    session->objects = g_ptr_array_new();
    GThread *thread = g_thread_try_new("rune-appmenu", worker, session, NULL);
    if (!thread) {
        session_free(session);
        return NULL;
    }
    g_thread_unref(thread);
    ++active_workers;
    return session;
}

static void queue(RuneLinuxMenu *menu, Operation op, RuneLinuxMenuTree *tree) {
    MenuSession *session = menu->session;
    Command *command = g_new(Command, 1);
    *command = (Command){op, menu, tree};
    g_async_queue_push(session->commands, command);
    g_main_context_wakeup(session->context);
}

RuneLinuxMenu *rune_linux_menu_open(RuneLinuxWindow *host, RuneLinuxMenuTree *tree) {
    RuneLinuxNativeHandles handles;
    RuneMenuTarget *target = rune_linux_native_handles(host, &handles) ? rune_menu_target_create(handles) : NULL;
    if (!target) {
        rune_menu_tree_free(tree);
        return NULL;
    }
    RuneLinuxMenu *menu = g_new0(RuneLinuxMenu, 1);
    menu->refs = 1;
    menu->target = target;
    menu->xid = (uint32_t)handles.xid;
    menu->window = rune_linux_id(host);
    menu->wake = rune_linux_wake_type(host);
    menu->actions = g_async_queue_new_full(g_free);
    g_mutex_lock(&lock);
    if (!next_id) atexit(rune_linux_menu_shutdown);
    menu->path = g_strdup_printf("/MenuBar/%" G_GUINT64_FORMAT, ++next_id);
    if (!shared) shared = start_session();
    if (shared) {
        menu->session = shared;
        ++shared->users;
        g_atomic_int_inc(&menu->refs);
        queue(menu, Register, tree);
    }
    bool created = shared != NULL;
    g_mutex_unlock(&lock);
    if (created) return menu;
    rune_menu_target_destroy(target);
    rune_menu_tree_free(tree);
    menu_unref(menu);
    return NULL;
}

void rune_linux_menu_update(RuneLinuxMenu *menu, RuneLinuxMenuTree *tree) {
    g_mutex_lock(&lock);
    if (shared && shared == menu->session) queue(menu, Update, tree);
    else rune_menu_tree_free(tree);
    g_mutex_unlock(&lock);
}

static void stop_worker(void) {
    MenuSession *session = shared;
    shared = NULL;
    g_cancellable_cancel(session->cancel);
    g_main_context_wakeup(session->context);
}

void rune_linux_menu_close(RuneLinuxMenu *menu) {
    if (!menu) return;
    rune_menu_target_destroy(menu->target);
    g_mutex_lock(&lock);
    menu->closed = true;
    if (shared && shared == menu->session) {
        queue(menu, Unregister, NULL);
        if (!--shared->users) stop_worker();
    }
    g_mutex_unlock(&lock);
    menu_unref(menu);
}

void rune_linux_menu_shutdown(void) {
    const gint64 deadline = g_get_monotonic_time() + 50000;
    g_mutex_lock(&lock);
    if (shared) stop_worker();
    while (active_workers && g_cond_wait_until(&stopped, &lock, deadline)) {}
    g_mutex_unlock(&lock);
}
#endif

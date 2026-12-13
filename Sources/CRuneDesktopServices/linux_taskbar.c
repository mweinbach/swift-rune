#if defined(__linux__) && !defined(__ANDROID__)
#include "include/RuneLinuxTaskbar.h"
#include <gio/gio.h>
#include <string.h>

#define AGGREGATOR "dev.rune.TaskbarBadge.Aggregator"
#define ENTRY_INTERFACE "com.canonical.Unity.LauncherEntry"
#define DBUS "org.freedesktop.DBus"
#define DBUS_PATH "/org/freedesktop/DBus"
#define TIMEOUT_MS 2000

static const char peer_xml[] =
    "<node><interface name='" AGGREGATOR "'>"
    "<method name='Report'><arg type='x' direction='in'/><arg type='y' direction='in'/>"
    "<arg type='b' direction='in'/></method>"
    "<method name='Clear'/></interface></node>";

struct RuneLinuxTaskbar {
    GMainContext *context;
    GMainLoop *loop;
    GThread *thread;
    GDBusConnection *connection;
    GDBusNodeInfo *node;
    GHashTable *bindings;
    void *user;
    RuneLinuxLauncherEvent event;
};

typedef struct {
    RuneLinuxTaskbar *bus;
    char *desktop;
    guint object;
} Binding;

static void notify(RuneLinuxTaskbar *bus, int event, const char *desktop, const char *sender,
                   int64_t count, uint8_t progress, int urgent) {
    if (!bus->connection) return;
    bus->event(bus, bus->user, event, desktop, sender, g_dbus_connection_get_unique_name(bus->connection),
               count, progress, urgent);
}

static void receive(GDBusConnection *connection, const gchar *sender, const gchar *path,
                    const gchar *interface, const gchar *method, GVariant *args,
                    GDBusMethodInvocation *reply, gpointer data) {
    Binding *binding = data;
    if (strcmp(method, "Report") == 0) {
        gint64 count;
        guchar progress;
        gboolean urgent;
        g_variant_get(args, "(xyb)", &count, &progress, &urgent);
        notify(binding->bus, RUNE_LAUNCHER_REPORT, binding->desktop, sender, count, progress, urgent);
    } else if (strcmp(method, "Clear") == 0) {
        notify(binding->bus, RUNE_LAUNCHER_CLEAR, binding->desktop, sender, 0, 0, 0);
    } else {
        g_dbus_method_invocation_return_error(reply, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_METHOD,
                                               "Unknown launcher method");
        return;
    }
    g_dbus_method_invocation_return_value(reply, NULL);
}

static const GDBusInterfaceVTable methods = { .method_call = receive };

static void name_changed(GDBusConnection *connection, const gchar *sender, const gchar *path,
                         const gchar *interface, const gchar *signal, GVariant *args, gpointer data) {
    RuneLinuxTaskbar *bus = data;
    const char *name, *old, *next;
    g_variant_get(args, "(&s&s&s)", &name, &old, &next);
    Binding *binding = g_hash_table_lookup(bus->bindings, name);
    if (binding) notify(bus, RUNE_LAUNCHER_OWNER, binding->desktop, next, 0, 0, 0);
    // Losing an unrelated well-known name does not mean the peer itself disconnected.
    if (name[0] == ':' && !*next) notify(bus, RUNE_LAUNCHER_VANISHED, NULL, name, 0, 0, 0);
}

static void free_binding(gpointer data) {
    Binding *binding = data;
    g_free(binding->desktop);
    g_free(binding);
}

static void unregister_binding(gpointer data) {
    Binding *binding = data;
    if (binding->object) g_dbus_connection_unregister_object(binding->bus->connection, binding->object);
}

static guint bus_name_call(RuneLinuxTaskbar *bus, const char *method, GVariant *args) {
    GVariant *reply = g_dbus_connection_call_sync(bus->connection, DBUS, DBUS_PATH, DBUS, method,
        args, G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, TIMEOUT_MS, NULL, NULL);
    guint code = 0;
    if (reply) {
        g_variant_get(reply, "(u)", &code);
        g_variant_unref(reply);
    }
    return code;
}

int rune_linux_launcher_acquire(RuneLinuxTaskbar *bus, const char *desktop, const char *name, const char *path) {
    if (!bus || !bus->connection || !bus->node || !desktop || !name || !path) return 0;
    if (!g_hash_table_contains(bus->bindings, name)) {
        Binding *binding = g_new0(Binding, 1);
        binding->bus = bus;
        binding->desktop = g_strdup(desktop);
        binding->object = g_dbus_connection_register_object(bus->connection, path, bus->node->interfaces[0],
                                                             &methods, binding, free_binding, NULL);
        if (!binding->object) {
            free_binding(binding);
            return 0;
        }
        g_hash_table_insert(bus->bindings, g_strdup(name), binding);
    }
    // Leave the connection queued. The daemon promotes it when the old publisher quits.
    guint result = bus_name_call(bus, "RequestName", g_variant_new("(su)", name, 0u));
    // A failed request falls back to single-process publishing. Only queue/exists imply a peer.
    return result != 2 && result != 3;
}

void rune_linux_launcher_release(RuneLinuxTaskbar *bus, const char *name) {
    if (!bus || !bus->connection || !name) return;
    bus_name_call(bus, "ReleaseName", g_variant_new("(s)", name));
    g_hash_table_remove(bus->bindings, name);
}

void rune_linux_launcher_send(RuneLinuxTaskbar *bus, const char *name, const char *path, int clear,
                              int64_t count, uint8_t progress, int urgent) {
    if (!bus || !bus->connection) return;
    GVariant *args = clear ? NULL : g_variant_new("(xyb)", (gint64)count, progress, urgent != 0);
    g_dbus_connection_call(bus->connection, name, path, AGGREGATOR, clear ? "Clear" : "Report", args,
                           G_VARIANT_TYPE_UNIT, G_DBUS_CALL_FLAGS_NO_AUTO_START, TIMEOUT_MS, NULL, NULL, NULL);
}

void rune_linux_launcher_emit(RuneLinuxTaskbar *bus, const char *uri, const char *path, int64_t count,
                              double progress, int visible, int urgent) {
    if (!bus || !bus->connection) return;
    GVariantBuilder props;
    g_variant_builder_init(&props, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&props, "{sv}", "count", g_variant_new_int64(MAX((gint64)count, 0)));
    g_variant_builder_add(&props, "{sv}", "count-visible", g_variant_new_boolean(count > 0));
    g_variant_builder_add(&props, "{sv}", "progress", g_variant_new_double(progress));
    g_variant_builder_add(&props, "{sv}", "progress-visible", g_variant_new_boolean(visible != 0));
    g_variant_builder_add(&props, "{sv}", "urgent", g_variant_new_boolean(urgent != 0));
    g_dbus_connection_emit_signal(bus->connection, NULL, path, ENTRY_INTERFACE, "Update",
                                  g_variant_new("(sa{sv})", uri, &props), NULL);
}

typedef struct { GMainLoop *loop; GDBusConnection *connection; } Connection;

static void connected(GObject *source, GAsyncResult *result, gpointer data) {
    Connection *attempt = data;
    attempt->connection = g_dbus_connection_new_for_address_finish(result, NULL);
    g_main_loop_quit(attempt->loop);
}

static gboolean timeout(gpointer data) {
    g_cancellable_cancel(G_CANCELLABLE(data));
    return G_SOURCE_REMOVE;
}

// A separate context keeps local updates queued until connection setup has completed.
static GDBusConnection *connect_bus(void) {
    gchar *address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!address) return NULL;
    GMainContext *context = g_main_context_new();
    g_main_context_push_thread_default(context);
    Connection attempt = { .loop = g_main_loop_new(context, FALSE) };
    GCancellable *cancel = g_cancellable_new();
    GSource *timer = g_timeout_source_new(5000);
    g_source_set_callback(timer, timeout, cancel, NULL);
    g_source_attach(timer, context);
    g_dbus_connection_new_for_address(address, G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT |
        G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION, NULL, cancel, connected, &attempt);
    g_main_loop_run(attempt.loop);
    g_source_destroy(timer);
    g_source_unref(timer);
    g_object_unref(cancel);
    g_main_loop_unref(attempt.loop);
    g_main_context_pop_thread_default(context);
    g_main_context_unref(context);
    g_free(address);
    return attempt.connection;
}

static gpointer worker(gpointer data) {
    RuneLinuxTaskbar *bus = data;
    bus->connection = connect_bus();
    g_main_context_push_thread_default(bus->context);
    guint watch = 0;
    if (bus->connection) {
        g_dbus_connection_set_exit_on_close(bus->connection, FALSE);
        bus->bindings = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, unregister_binding);
        bus->node = g_dbus_node_info_new_for_xml(peer_xml, NULL);
        watch = g_dbus_connection_signal_subscribe(bus->connection, DBUS, DBUS, "NameOwnerChanged",
            DBUS_PATH, NULL, G_DBUS_SIGNAL_FLAGS_NONE, name_changed, bus, NULL);
    }
    g_main_loop_run(bus->loop);
    if (bus->connection) {
        if (watch) g_dbus_connection_signal_unsubscribe(bus->connection, watch);
        g_hash_table_destroy(bus->bindings);
        if (bus->node) g_dbus_node_info_unref(bus->node);
        if (!g_dbus_connection_is_closed(bus->connection)) {
            g_dbus_connection_flush_sync(bus->connection, NULL, NULL);
            g_dbus_connection_close_sync(bus->connection, NULL, NULL);
        }
        g_clear_object(&bus->connection);
    }
    g_main_context_pop_thread_default(bus->context);
    return NULL;
}

RuneLinuxTaskbar *rune_linux_launcher_start(void *context, RuneLinuxLauncherEvent event) {
    if (!event) return NULL;
    RuneLinuxTaskbar *bus = g_new0(RuneLinuxTaskbar, 1);
    bus->context = g_main_context_new();
    bus->loop = g_main_loop_new(bus->context, FALSE);
    bus->event = event;
    bus->user = context;
    bus->thread = g_thread_try_new("rune-taskbar", worker, bus, NULL);
    if (!bus->thread) {
        g_main_loop_unref(bus->loop);
        g_main_context_unref(bus->context);
        g_free(bus);
        return NULL;
    }
    return bus;
}

typedef struct {
    RuneLinuxTaskbar *bus;
    int event;
    char *desktop;
    int64_t count;
    uint8_t progress;
    int urgent;
} Update;

static gboolean deliver(gpointer data) {
    Update *update = data;
    if (update->event < 0) g_main_loop_quit(update->bus->loop);
    else notify(update->bus, update->event, update->desktop, NULL, update->count, update->progress, update->urgent);
    return G_SOURCE_REMOVE;
}

static void free_update(gpointer data) {
    Update *update = data;
    g_free(update->desktop);
    g_free(update);
}

static void queue(RuneLinuxTaskbar *bus, int event, const char *desktop, int64_t count, uint8_t progress, int urgent) {
    if (!bus) return;
    Update *update = g_new(Update, 1);
    *update = (Update){bus, event, g_strdup(desktop), count, progress, urgent};
    GSource *source = g_idle_source_new();
    g_source_set_priority(source, G_PRIORITY_DEFAULT);
    g_source_set_callback(source, deliver, update, free_update);
    g_source_attach(source, bus->context);
    g_source_unref(source);
}

void rune_linux_launcher_post(RuneLinuxTaskbar *bus, const char *desktop, int64_t count, uint8_t progress, int urgent) {
    queue(bus, RUNE_LAUNCHER_LOCAL, desktop, count, progress, urgent);
}

void rune_linux_launcher_multiprocess(RuneLinuxTaskbar *bus, int enabled) {
    queue(bus, RUNE_LAUNCHER_MULTIPROCESS, NULL, enabled != 0, 0, 0);
}

void rune_linux_launcher_close(RuneLinuxTaskbar *bus) {
    if (!bus) return;
    queue(bus, -1, NULL, 0, 0, 0);
    g_thread_join(bus->thread);
    g_main_loop_unref(bus->loop);
    g_main_context_unref(bus->context);
    g_free(bus);
}
#endif

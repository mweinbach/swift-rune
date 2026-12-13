// The primary instance's org.freedesktop.Application endpoint. Use a private
// connection and context so a busy GTK/SDL thread cannot block service or
// lose a name needed by the process taking over during relaunch.
#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneLinuxApplicationBus.h"
#include <gio/gio.h>
#include <unistd.h>

static const char xml[] =
    "<node><interface name='org.freedesktop.Application'>"
    "<method name='Activate'><arg type='a{sv}' direction='in'/></method>"
    "<method name='Open'><arg type='as' direction='in'/><arg type='a{sv}' direction='in'/></method>"
    "<method name='ActivateAction'><arg type='s' direction='in'/><arg type='av' direction='in'/>"
    "<arg type='a{sv}' direction='in'/></method>"
    "</interface></node>";

struct RuneLinuxApplicationBus {
    gint refs;
    GMutex lock;
    GCond done;
    GThread *worker;
    gboolean finished;
    char *name;
    char *path;
    RuneLinuxApplicationOpen receive;
    GMainContext *context;
    GCancellable *cancel;
    // Only used by the service thread.
    GDBusConnection *connection;
    gboolean connected;
};

static void bus_unref(RuneLinuxApplicationBus *bus) {
    if (!g_atomic_int_dec_and_test(&bus->refs)) return;
    g_free(bus->name);
    g_free(bus->path);
    g_object_unref(bus->cancel);
    g_main_context_unref(bus->context);
    g_mutex_clear(&bus->lock);
    g_cond_clear(&bus->done);
    g_free(bus);
}

static void dispatch(GDBusConnection *connection, const char *sender, const char *path,
                     const char *interface, const char *method, GVariant *parameters,
                     GDBusMethodInvocation *call, gpointer data) {
    (void)connection; (void)sender; (void)path; (void)interface;
    RuneLinuxApplicationBus *bus = data;
    // The statically registered signatures put platform_data last on all
    // three methods. A named action reopens the app like Activate.
    GVariant *platform = g_variant_get_child_value(parameters, g_variant_n_children(parameters) - 1);
    const char *token = NULL;
    if (!g_variant_lookup(platform, "activation-token", "&s", &token) || !*token) {
        if (!g_variant_lookup(platform, "desktop-startup-id", "&s", &token) || !*token)
            token = NULL;
    }
    const char **uris = NULL;
    gsize count = 0;
    GVariant *values = NULL;
    if (g_str_equal(method, "Open")) {
        values = g_variant_get_child_value(parameters, 0);
        uris = g_variant_get_strv(values, &count);
    }
    bus->receive(uris, count, token);
    g_dbus_method_invocation_return_value(call, NULL);
    g_free(uris);
    if (values) g_variant_unref(values);
    g_variant_unref(platform);
}

static const GDBusInterfaceVTable methods = { .method_call = dispatch };

static void connected(GObject *source, GAsyncResult *result, gpointer data) {
    (void)source;
    RuneLinuxApplicationBus *bus = data;
    bus->connection = g_dbus_connection_new_for_address_finish(result, NULL);
    bus->connected = TRUE;
}

static gboolean expire(gpointer cancel) {
    g_cancellable_cancel(cancel);
    return G_SOURCE_REMOVE;
}

static char *session_address(void) {
    const char *address = g_getenv("DBUS_SESSION_BUS_ADDRESS");
    if (address && *address) return g_strdup(address);
    const char *dir = g_getenv("XDG_RUNTIME_DIR");
    char *escaped = dir && *dir ? g_dbus_address_escape_value(dir) : NULL;
    char *path = escaped ? g_strdup_printf("unix:path=%s/bus", escaped)
                         : g_strdup_printf("unix:path=/run/user/%u/bus", (unsigned)getuid());
    g_free(escaped);
    return path;
}

static guint name_call(RuneLinuxApplicationBus *bus, gboolean request, gint timeout) {
    GVariant *reply = g_dbus_connection_call_sync(
        bus->connection, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
        request ? "RequestName" : "ReleaseName",
        request ? g_variant_new("(su)", bus->name, 4u /* DO_NOT_QUEUE */) : g_variant_new("(s)", bus->name),
        G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, timeout, request ? bus->cancel : NULL, NULL);
    if (!reply) return 0;
    guint result;
    g_variant_get(reply, "(u)", &result);
    g_variant_unref(reply);
    return result;
}

static gpointer serve(gpointer data) {
    RuneLinuxApplicationBus *bus = data;
    g_mutex_lock(&bus->lock);
    bus->worker = g_thread_self();
    g_mutex_unlock(&bus->lock);
    g_main_context_push_thread_default(bus->context);
    // Bound authentication and RequestName together. The async completion
    // remains owned by this worker even if shutdown interrupts authentication.
    gint64 deadline = g_get_monotonic_time() + 5 * G_TIME_SPAN_SECOND;
    GSource *timer = g_timeout_source_new(5000);
    g_source_set_callback(timer, expire, bus->cancel, NULL);
    g_source_attach(timer, bus->context);
    char *address = session_address();
    g_dbus_connection_new_for_address(address,
        G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION,
        NULL, bus->cancel, connected, bus);
    g_free(address);
    while (!bus->connected) g_main_context_iteration(bus->context, TRUE);
    g_source_destroy(timer);
    g_source_unref(timer);
    if (bus->connection) {
        g_dbus_connection_set_exit_on_close(bus->connection, FALSE);
        GDBusNodeInfo *node = g_dbus_node_info_new_for_xml(xml, NULL);
        guint registered = node ? g_dbus_connection_register_object(
            bus->connection, bus->path, node->interfaces[0], &methods, bus, NULL, NULL) : 0;
        gint remaining = (gint)((deadline - g_get_monotonic_time()) / G_TIME_SPAN_MILLISECOND);
        guint reply = registered && remaining > 0 ? name_call(bus, TRUE, remaining) : 0;
        if (reply == 1 || reply == 4) { // PRIMARY_OWNER or ALREADY_OWNER
            while (!g_cancellable_is_cancelled(bus->cancel) && !g_dbus_connection_is_closed(bus->connection))
                g_main_context_iteration(bus->context, TRUE);
            name_call(bus, FALSE, 1000);
        }
        if (registered) g_dbus_connection_unregister_object(bus->connection, registered);
        if (node) g_dbus_node_info_unref(node);
        g_dbus_connection_close_sync(bus->connection, NULL, NULL);
        g_object_unref(bus->connection);
    }
    g_main_context_pop_thread_default(bus->context);
    g_mutex_lock(&bus->lock);
    bus->finished = TRUE;
    g_cond_signal(&bus->done);
    g_mutex_unlock(&bus->lock);
    bus_unref(bus);
    return NULL;
}

RuneLinuxApplicationBus *rune_linux_application_serve(const char *name, const char *path,
                                                      RuneLinuxApplicationOpen receive) {
    if (!name || !path || !receive || !g_dbus_is_name(name) || *name == ':' || !g_variant_is_object_path(path))
        return NULL;
    RuneLinuxApplicationBus *bus = g_new0(RuneLinuxApplicationBus, 1);
    bus->refs = 2;
    g_mutex_init(&bus->lock);
    g_cond_init(&bus->done);
    bus->name = g_strdup(name);
    bus->path = g_strdup(path);
    bus->receive = receive;
    bus->context = g_main_context_new();
    bus->cancel = g_cancellable_new();
    GThread *thread = g_thread_try_new("rune-instance-dbus", serve, bus, NULL);
    if (!thread) {
        bus->refs = 1;
        bus_unref(bus);
        return NULL;
    }
    g_thread_unref(thread);
    return bus;
}

void rune_linux_application_release(RuneLinuxApplicationBus *bus) {
    if (!bus) return;
    gint64 deadline = g_get_monotonic_time() + 2 * G_TIME_SPAN_SECOND;
    g_cancellable_cancel(bus->cancel);
    g_main_context_wakeup(bus->context);
    g_mutex_lock(&bus->lock);
    while (!bus->finished && bus->worker != g_thread_self())
        if (!g_cond_wait_until(&bus->done, &bus->lock, deadline)) break;
    g_mutex_unlock(&bus->lock);
    bus_unref(bus);
}
#endif

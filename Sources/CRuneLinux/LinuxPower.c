#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneLinuxPower.h"
#include <gio/gio.h>
#include <unistd.h>

#define LOGIN "org.freedesktop.login1"
#define MANAGER LOGIN ".Manager"
#define SESSION LOGIN ".Session"
#define ROOT "/org/freedesktop/login1"
#define PROPERTIES "org.freedesktop.DBus.Properties"

/* The system bus may take seconds to become available. All lookup and
 * subscription work runs on a private GLib context. Stop only signals it. */
struct RuneLinuxPower {
    gint refs;
    GMainContext *loop;
    GCancellable *stop;
    RuneLinuxPowerSignal signal;
    RuneLinuxPowerDrop drop;
    void *context;
    GDBusConnection *connection;
    gboolean connected;
};

static void release_watch(RuneLinuxPower *watch) {
    if (!g_atomic_int_dec_and_test(&watch->refs)) return;
    g_main_context_unref(watch->loop);
    g_object_unref(watch->stop);
    g_free(watch);
}

static void receive_signal(GDBusConnection *connection, const gchar *sender, const gchar *path,
                           const gchar *interface, const gchar *name, GVariant *parameters, gpointer data) {
    (void)connection; (void)sender; (void)path; (void)interface;
    RuneLinuxPower *watch = data;
    if (g_cancellable_is_cancelled(watch->stop)) return;
    gboolean value = FALSE;
    if (g_str_equal(name, "PrepareForSleep")) {
        if (!g_variant_is_of_type(parameters, G_VARIANT_TYPE("(b)"))) return;
        g_variant_get(parameters, "(b)", &value);
        watch->signal(watch->context, 0, value);
        return;
    }
    if (!g_variant_is_of_type(parameters, G_VARIANT_TYPE("(sa{sv}as)"))) return;
    const gchar *changed;
    g_variant_get_child(parameters, 0, "&s", &changed);
    GVariant *properties = g_variant_get_child_value(parameters, 1);
    const gboolean locked = g_str_equal(changed, SESSION) &&
        g_variant_lookup(properties, "LockedHint", "b", &value);
    g_variant_unref(properties);
    if (locked) watch->signal(watch->context, 1, value);
}

static gchar *session_path(GDBusConnection *connection, RuneLinuxPower *watch, gint64 until) {
    for (unsigned attempt = 0; attempt < 2; ++attempt) {
        gint64 left_ms = (until - g_get_monotonic_time()) / 1000;
        if (left_ms <= 0 || g_cancellable_is_cancelled(watch->stop)) return NULL;
        GVariant *result = g_dbus_connection_call_sync(connection, LOGIN, ROOT, MANAGER,
            attempt ? "GetSession" : "GetSessionByPID",
            attempt ? g_variant_new("(s)", "auto") : g_variant_new("(u)", (guint32)getpid()),
            G_VARIANT_TYPE("(o)"), G_DBUS_CALL_FLAGS_NONE, (gint)left_ms, watch->stop, NULL);
        if (result) {
            gchar *path;
            g_variant_get(result, "(o)", &path);
            g_variant_unref(result);
            return path;
        }
    }
    return NULL;
}

static void connected(GObject *source, GAsyncResult *result, gpointer data) {
    (void)source;
    RuneLinuxPower *watch = data;
    watch->connection = g_dbus_connection_new_for_address_finish(result, NULL);
    watch->connected = TRUE;
}

static gboolean expire(gpointer data) {
    g_cancellable_cancel(data);
    return G_SOURCE_REMOVE;
}

static gpointer power_worker(gpointer data) {
    RuneLinuxPower *watch = data;
    g_main_context_push_thread_default(watch->loop);
    const gint64 deadline = g_get_monotonic_time() + 10 * G_TIME_SPAN_SECOND;
    gchar *address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SYSTEM, watch->stop, NULL);
    if (address) {
        GSource *timer = g_timeout_source_new(10000);
        g_source_set_callback(timer, expire, watch->stop, NULL);
        g_source_attach(timer, watch->loop);
        g_dbus_connection_new_for_address(address,
            G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION,
            NULL, watch->stop, connected, watch);
        g_free(address);
        while (!watch->connected) g_main_context_iteration(watch->loop, TRUE);
        g_source_destroy(timer);
        g_source_unref(timer);
    }
    GDBusConnection *connection = watch->connection;
    if (connection) {
        g_dbus_connection_set_exit_on_close(connection, FALSE);
        guint sleep = g_dbus_connection_signal_subscribe(connection, LOGIN, MANAGER, "PrepareForSleep",
            ROOT, NULL, G_DBUS_SIGNAL_FLAGS_NONE, receive_signal, watch, NULL);
        /* Login sessions are optional. For example, a container can still
         * receive sleep notifications without a session of its own. */
        gchar *path = session_path(connection, watch, deadline);
        guint lock = path ? g_dbus_connection_signal_subscribe(connection, LOGIN, PROPERTIES, "PropertiesChanged",
            path, SESSION, G_DBUS_SIGNAL_FLAGS_NONE, receive_signal, watch, NULL) : 0;
        g_free(path);
        while (sleep && !g_cancellable_is_cancelled(watch->stop) && !g_dbus_connection_is_closed(connection))
            g_main_context_iteration(watch->loop, TRUE);
        if (sleep) g_dbus_connection_signal_unsubscribe(connection, sleep);
        if (lock) g_dbus_connection_signal_unsubscribe(connection, lock);
        g_dbus_connection_close(connection, NULL, NULL, NULL);
        g_object_unref(connection);
        while (g_main_context_iteration(watch->loop, FALSE)) {}
    }
    g_main_context_pop_thread_default(watch->loop);
    watch->drop(watch->context);
    release_watch(watch);
    return NULL;
}

RuneLinuxPower *rune_linux_power_start(void *context, RuneLinuxPowerSignal signal, RuneLinuxPowerDrop drop) {
    if (!signal || !drop) return NULL;
    RuneLinuxPower *watch = g_new0(RuneLinuxPower, 1);
    watch->refs = 2;
    watch->loop = g_main_context_new();
    watch->stop = g_cancellable_new();
    watch->signal = signal;
    watch->drop = drop;
    watch->context = context;
    GThread *thread = g_thread_try_new("rune-power", power_worker, watch, NULL);
    if (!thread) {
        watch->refs = 1;
        release_watch(watch);
        return NULL;
    }
    g_thread_unref(thread);
    return watch;
}

void rune_linux_power_stop(RuneLinuxPower *watch) {
    if (!watch) return;
    g_cancellable_cancel(watch->stop);
    g_main_context_wakeup(watch->loop);
    release_watch(watch);
}
#endif

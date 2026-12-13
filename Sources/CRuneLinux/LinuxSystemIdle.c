// crates/rune/src/power/linux.rs, system_idle_time
#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneLinuxPower.h"
#include <gio/gio.h>
#include <unistd.h>

enum { rpc_timeout_ms = 500 };
#define MUTTER "org.gnome.Mutter.IdleMonitor"
#define SAVER "org.freedesktop.ScreenSaver"

typedef struct {
    const char *destination, *path, *method;
    RuneLinuxIdleUnit unit;
} IdleBackend;

static const IdleBackend backends[] = {
    { MUTTER, "/org/gnome/Mutter/IdleMonitor/Core", "GetIdletime", RuneLinuxIdleMilliseconds },
    { SAVER, "/org/freedesktop/ScreenSaver", "GetSessionIdleTime", RuneLinuxIdleSeconds },
    { SAVER, "/ScreenSaver", "GetSessionIdleTime", RuneLinuxIdleSeconds },
};

struct RuneLinuxIdleSession {
    GDBusConnection *connection;
    const IdleBackend *preferred;
};

RuneLinuxIdleSession *rune_linux_idle_create(void) {
    return g_new0(RuneLinuxIdleSession, 1);
}

static void reset(RuneLinuxIdleSession *session) {
    g_clear_object(&session->connection);
    session->preferred = NULL;
}

void rune_linux_idle_destroy(RuneLinuxIdleSession *session) {
    if (session) reset(session);
    g_free(session);
}

static gboolean expire(gpointer data) {
    g_cancellable_cancel(data);
    return G_SOURCE_REMOVE;
}

typedef struct {
    GDBusConnection *connection;
    gboolean done;
} PendingConnection;

static void connected(GObject *source, GAsyncResult *result, gpointer data) {
    (void)source;
    PendingConnection *pending = data;
    pending->connection = g_dbus_connection_new_for_address_finish(result, NULL);
    pending->done = TRUE;
}

/* Authenticate on the worker's private context with a deadline. A private
 * connection never changes exit-on-close on a shared GTK or portal client.
 * Without a configured bus, try the user's socket without autolaunching one. */
static GDBusConnection *connect_session(void) {
    const char *address = g_getenv("DBUS_SESSION_BUS_ADDRESS");
    char *fallback = NULL;
    if (!address || !*address) {
        const char *dir = g_getenv("XDG_RUNTIME_DIR");
        char *escaped = dir && *dir ? g_dbus_address_escape_value(dir) : NULL;
        fallback = escaped ? g_strdup_printf("unix:path=%s/bus", escaped)
                           : g_strdup_printf("unix:path=/run/user/%u/bus", (unsigned)getuid());
        g_free(escaped);
        address = fallback;
    }
    PendingConnection pending = {0};
    GMainContext *context = g_main_context_new();
    g_main_context_push_thread_default(context);
    GCancellable *cancel = g_cancellable_new();
    GSource *deadline = g_timeout_source_new(rpc_timeout_ms);
    g_source_set_callback(deadline, expire, cancel, NULL);
    g_source_attach(deadline, context);
    g_dbus_connection_new_for_address(address,
        G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION,
        NULL, cancel, connected, &pending);
    g_free(fallback);
    while (!pending.done) g_main_context_iteration(context, TRUE);
    g_source_destroy(deadline);
    g_source_unref(deadline);
    g_object_unref(cancel);
    g_main_context_pop_thread_default(context);
    g_main_context_unref(context);
    if (pending.connection) g_dbus_connection_set_exit_on_close(pending.connection, FALSE);
    return pending.connection;
}

static RuneLinuxIdleUnit probe(RuneLinuxIdleSession *session, const IdleBackend *backend, uint64_t *value) {
    const gboolean millis = backend->unit == RuneLinuxIdleMilliseconds;
    GError *error = NULL;
    GVariant *reply = g_dbus_connection_call_sync(session->connection, backend->destination,
        backend->path, backend->destination, backend->method, NULL,
        millis ? G_VARIANT_TYPE("(t)") : G_VARIANT_TYPE("(u)"),
        G_DBUS_CALL_FLAGS_NONE, rpc_timeout_ms, NULL, &error);
    if (!reply) {
        if (g_dbus_connection_is_closed(session->connection) ||
            g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CLOSED) ||
            g_error_matches(error, G_IO_ERROR, G_IO_ERROR_BROKEN_PIPE) ||
            g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_DISCONNECTED)) {
            reset(session);
        }
        g_clear_error(&error);
        return RuneLinuxIdleUnavailable;
    }
    if (millis) {
        guint64 ms;
        g_variant_get(reply, "(t)", &ms);
        *value = ms;
    } else {
        guint32 seconds;
        g_variant_get(reply, "(u)", &seconds);
        *value = seconds;
    }
    g_variant_unref(reply);
    session->preferred = backend;
    return backend->unit;
}

RuneLinuxIdleUnit rune_linux_idle_query(RuneLinuxIdleSession *session, uint64_t *value) {
    if (!session || !value) return RuneLinuxIdleUnavailable;
    if (!session->connection) session->connection = connect_session();
    if (!session->connection) return RuneLinuxIdleUnavailable;
    const IdleBackend *preferred = session->preferred;
    if (preferred) {
        RuneLinuxIdleUnit result = probe(session, preferred, value);
        if (result || !session->connection) return result;
    }
    for (size_t i = 0; i < G_N_ELEMENTS(backends); ++i) {
        if (&backends[i] == preferred) continue;
        RuneLinuxIdleUnit result = probe(session, &backends[i], value);
        if (result || !session->connection) return result;
    }
    session->preferred = NULL;
    return RuneLinuxIdleUnavailable;
}
#endif

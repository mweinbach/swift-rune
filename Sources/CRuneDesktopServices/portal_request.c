#if defined(__linux__) && !defined(__ANDROID__)
#include "portal_request.h"
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>

/* A slow bus handshake has the same deadline as an RPC. Run the handshake
   and its cancellable on a private context to avoid driving a window here. */
typedef struct {
    GDBusConnection *bus;
    GError *error;
    gboolean done;
} PortalBus;

static void connected(GObject *object, GAsyncResult *result, gpointer data) {
    (void)object;
    PortalBus *opening = data;
    opening->bus = g_dbus_connection_new_for_address_finish(result, &opening->error);
    opening->done = TRUE;
}

static gboolean expire_connect(gpointer data) {
    g_cancellable_cancel(data);
    return G_SOURCE_REMOVE;
}

GDBusConnection *rune_portal_open_session(GMainContext *context, guint rpc_ms, GError **error) {
    g_autofree char *address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, NULL, error);
    if (!address) return NULL;
    g_autoptr(GCancellable) cancel = g_cancellable_new();
    g_autoptr(GSource) deadline = g_timeout_source_new(rpc_ms);
    g_source_set_callback(deadline, expire_connect, cancel, NULL);
    g_source_attach(deadline, context);
    PortalBus opening = {0};
    g_dbus_connection_new_for_address(address, G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT |
        G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION, NULL, cancel, connected, &opening);
    while (!opening.done) g_main_context_iteration(context, TRUE);
    g_source_destroy(deadline);
    if (opening.error) g_propagate_error(error, opening.error);
    return opening.bus;
}

static _Atomic uint64_t sequence = 1;
char *rune_portal_token(const char *prefix) {
    uint64_t number = atomic_fetch_add_explicit(&sequence, 1, memory_order_relaxed);
    return g_strdup_printf("rune_%s_%" G_GUINT64_FORMAT, prefix, (guint64)number);
}

static gboolean component(const char *value) {
    if (!value || !*value) return FALSE;
    for (; *value; ++value)
        if (!g_ascii_isalnum(*value) && *value != '_') return FALSE;
    return TRUE;
}
char *rune_portal_request_path(const char *name, const char *token) {
    if (!name || !component(token)) return NULL;
    while (*name == ':') ++name;
    g_autofree char *sender = g_strdelimit(g_strdup(name), ".", '_');
    if (!component(sender)) return NULL;
    return g_strdup_printf(RUNE_PORTAL_PATH "/request/%s/%s", sender, token);
}
int rune_portal_unavailable_name(const char *name) {
    const char *const names[] = {
        "ServiceUnknown", "NameHasNoOwner", "UnknownInterface", "UnknownMethod", "UnknownObject",
        "Spawn.ExecFailed", "Spawn.ForkFailed", "Spawn.ChildExited", "Spawn.ChildSignaled",
        "Spawn.Failed", "Spawn.ServiceNotFound", "Spawn.FileInvalid", "Spawn.PermissionsInvalid", NULL
    };
    const char prefix[] = "org.freedesktop.DBus.Error.";
    return name && g_str_has_prefix(name, prefix) && g_strv_contains(names, name + sizeof(prefix) - 1);
}
void rune_portal_register(GDBusConnection *bus, const char *app_id, int rpc_ms, GCancellable *cancel) {
    if (!app_id || !*app_id || g_cancellable_is_cancelled(cancel)) return;
    g_autofree char *identifier = g_strstrip(g_strdup(app_id));
    if (!*identifier) return;
    GVariant *registered = g_dbus_connection_call_sync(bus, RUNE_PORTAL_NAME, RUNE_PORTAL_PATH,
        RUNE_PORTAL_REGISTRY, "Register", g_variant_new("(sa{sv})", identifier, NULL),
        NULL, 0, rpc_ms, cancel, NULL);
    if (registered) g_variant_unref(registered);
}

typedef struct {
    const char *path;
    GDBusConnection *bus;
    gboolean done;
    RunePortalResult result;
    guint status;
    GVariant *values;
} Response;

static void on_signal(GDBusConnection *bus, const char *sender, const char *path,
                      const char *interface, const char *signal, GVariant *args, gpointer data) {
    (void)bus; (void)sender; (void)interface; (void)signal;
    Response *reply = data;
    if (reply->done || !g_str_equal(path, reply->path)) return;
    reply->done = TRUE;
    if (!g_variant_is_of_type(args, G_VARIANT_TYPE("(ua{sv})"))) {
        reply->result = RUNE_PORTAL_ERROR;
        return;
    }
    g_variant_get(args, "(u@a{sv})", &reply->status, &reply->values);
    reply->result = RUNE_PORTAL_RESPONSE;
}
static void on_owner(GDBusConnection *bus, const char *sender, const char *path,
                     const char *interface, const char *signal, GVariant *args, gpointer data) {
    (void)bus; (void)sender; (void)path; (void)interface; (void)signal;
    Response *reply = data;
    if (reply->done || !g_variant_is_of_type(args, G_VARIANT_TYPE("(sss)"))) return;
    const char *old;
    g_variant_get_child(args, 1, "&s", &old);
    if (*old) { reply->done = TRUE; reply->result = RUNE_PORTAL_DISCONNECTED; }
}
static gboolean check_connection(gpointer data) {
    Response *reply = data;
    if (!reply->done && g_dbus_connection_is_closed(reply->bus)) {
        reply->done = TRUE;
        reply->result = RUNE_PORTAL_DISCONNECTED;
    }
    return G_SOURCE_CONTINUE;
}
static gboolean timeout(gpointer data) {
    Response *reply = data;
    if (!reply->done) { reply->done = TRUE; reply->result = RUNE_PORTAL_TIMED_OUT; }
    return G_SOURCE_REMOVE;
}
static gboolean cancelled(GCancellable *cancel, gpointer data) {
    (void)cancel;
    Response *reply = data;
    if (!reply->done) { reply->done = TRUE; reply->result = RUNE_PORTAL_CANCELLED; }
    return G_SOURCE_REMOVE;
}
static void close_request(GDBusConnection *bus, const char *destination, const char *path, int timeout_ms) {
    GVariant *answer = g_dbus_connection_call_sync(bus, destination, path, RUNE_PORTAL_REQUEST,
        "Close", NULL, G_VARIANT_TYPE_UNIT, G_DBUS_CALL_FLAGS_NO_AUTO_START, timeout_ms, NULL, NULL);
    if (answer) g_variant_unref(answer);
}
static RunePortalResult classify(GError *error) {
    if (g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CANCELLED)) return RUNE_PORTAL_CANCELLED;
    if (g_error_matches(error, G_IO_ERROR, G_IO_ERROR_TIMED_OUT) ||
        g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_TIMEOUT) ||
        g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_TIMED_OUT)) return RUNE_PORTAL_TIMED_OUT;
    if (g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CLOSED) ||
        g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_DISCONNECTED)) return RUNE_PORTAL_DISCONNECTED;
    g_autofree char *name = error ? g_dbus_error_get_remote_error(error) : NULL;
    return rune_portal_unavailable_name(name) ? RUNE_PORTAL_UNAVAILABLE : RUNE_PORTAL_ERROR;
}

RunePortalResult rune_portal_request(GDBusConnection *bus, const char *destination, const char *interface,
    const char *method, const char *token, GVariant *parameters, GUnixFDList *files,
    int rpc_ms, unsigned response_ms, GCancellable *cancel,
    guint *status, GVariant **values, GError **error) {
    g_autoptr(GVariant) args = g_variant_ref_sink(parameters);
    g_autofree char *path = rune_portal_request_path(g_dbus_connection_get_unique_name(bus), token);
    if (!path) return RUNE_PORTAL_UNAVAILABLE;
    if (g_cancellable_is_cancelled(cancel)) return RUNE_PORTAL_CANCELLED;
    g_autoptr(GMainContext) context = g_main_context_new();
    g_main_context_push_thread_default(context);
    Response reply = { .path = path, .bus = bus, .status = G_MAXUINT, .result = RUNE_PORTAL_ERROR };
    /* A portal may immediately reply, even before returning an alternate
       object path. Subscribe first, then match against the actual path. */
    guint response = g_dbus_connection_signal_subscribe(bus, destination, RUNE_PORTAL_REQUEST,
        "Response", NULL, NULL, 0, on_signal, &reply, NULL);
    guint owner = g_dbus_connection_signal_subscribe(bus, "org.freedesktop.DBus", "org.freedesktop.DBus",
        "NameOwnerChanged", "/org/freedesktop/DBus", destination, 0, on_owner, &reply, NULL);
    g_autoptr(GError) failure = NULL;
    g_autoptr(GVariant) request = g_dbus_connection_call_with_unix_fd_list_sync(bus, destination,
        RUNE_PORTAL_PATH, interface, method, args, G_VARIANT_TYPE("(o)"),
        destination[0] == ':' ? G_DBUS_CALL_FLAGS_NO_AUTO_START : G_DBUS_CALL_FLAGS_NONE,
        rpc_ms, files, NULL, cancel, &failure);
    if (!request) {
        reply.result = classify(failure);
        if (failure) g_propagate_error(error, g_steal_pointer(&failure));
    } else {
        g_variant_get(request, "(&o)", &reply.path);
        g_autoptr(GSource) check = g_timeout_source_new_seconds(1);
        g_source_set_callback(check, check_connection, &reply, NULL);
        g_source_attach(check, context);
        g_autoptr(GSource) deadline = response_ms ? g_timeout_source_new(response_ms) : NULL;
        g_autoptr(GSource) abort = cancel ? g_cancellable_source_new(cancel) : NULL;
        if (deadline) {
            g_source_set_callback(deadline, timeout, &reply, NULL);
            g_source_attach(deadline, context);
        }
        if (abort) {
            g_source_set_callback(abort, G_SOURCE_FUNC(cancelled), &reply, NULL);
            g_source_attach(abort, context);
        }
        while (!reply.done) g_main_context_iteration(context, TRUE);
        if (abort) g_source_destroy(abort);
        if (deadline) g_source_destroy(deadline);
        g_source_destroy(check);
    }
    g_dbus_connection_signal_unsubscribe(bus, response);
    g_dbus_connection_signal_unsubscribe(bus, owner);
    if (reply.result == RUNE_PORTAL_CANCELLED || reply.result == RUNE_PORTAL_TIMED_OUT)
        close_request(bus, destination, reply.path, rpc_ms);
    g_main_context_pop_thread_default(context);
    if (status) *status = reply.status;
    if (values) *values = reply.values;
    else if (reply.values) g_variant_unref(reply.values);
    return reply.result;
}
#endif

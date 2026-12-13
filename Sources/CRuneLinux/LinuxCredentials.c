// freedesktop Secret Service 0.2. Scope queries by Rune schema and service,
// keeping collection choice, unlock verification and account policy in Swift.
#ifdef __linux__
#include "RuneLinuxCredentials.h"
#include <gio/gio.h>
#include <string.h>

#define SERVICE "org.freedesktop.Secret.Service"
#define ITEM "org.freedesktop.Secret.Item"
#define COLLECTION "org.freedesktop.Secret.Collection"
#define PROMPT "org.freedesktop.Secret.Prompt"
#define ROOT "/org/freedesktop/secrets"
#define RPC_TIMEOUT 25000
#define ANSWER_TIMEOUT 300

struct RuneSecretSession {
    GDBusConnection *connection;
    char *owner;
    char *path;
    RuneSecretReply reply;
    GVariant *secret;
};

static void reset(RuneSecretSession *s) {
    g_free(s->reply.remote_error);
    g_free(s->reply.path);
    g_free(s->reply.prompt);
    g_strfreev(s->reply.paths);
    g_strfreev(s->reply.locked);
    g_clear_pointer(&s->secret, g_variant_unref);
    s->reply = (RuneSecretReply){0};
}

static void failure(RuneSecretSession *s, GError *error) {
    s->reply.failed = 1;
    if (error) {
        // Never copy an untrusted daemon's diagnostic into a Swift error.
        s->reply.remote_error = g_dbus_error_get_remote_error(error);
        s->reply.denied = g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_ACCESS_DENIED);
        g_error_free(error);
    }
}

static GVariant *call(RuneSecretSession *s, const char *path, const char *interface,
                      const char *method, GVariant *args, const char *type) {
    reset(s);
    GError *error = NULL;
    GVariant *value = g_dbus_connection_call_sync(s->connection, s->owner, path, interface, method,
        args, G_VARIANT_TYPE(type), G_DBUS_CALL_FLAGS_NO_AUTO_START, RPC_TIMEOUT, NULL, &error);
    if (!value) failure(s, error);
    return value;
}

RuneSecretSession *rune_secret_session_new(void) {
    return g_new0(RuneSecretSession, 1);
}

const RuneSecretReply *rune_secret_open(RuneSecretSession *s) {
    GError *error = NULL;
    // Keep each session independent. Losing a shared g_bus_get() connection
    // can terminate the process and concurrent sessions would share a sender.
    g_autofree char *address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, NULL, &error);
    if (address) {
        s->connection = g_dbus_connection_new_for_address_sync(address,
            G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION,
            NULL, NULL, &error);
    }
    if (!s->connection) {
        failure(s, error);
        return &s->reply;
    }

    // Activate the service once and pin the session (including prompt signals)
    // to this peer's unique bus name, even if the daemon is replaced.
    g_autoptr(GDBusProxy) proxy = g_dbus_proxy_new_sync(s->connection,
        G_DBUS_PROXY_FLAGS_DO_NOT_LOAD_PROPERTIES | G_DBUS_PROXY_FLAGS_DO_NOT_CONNECT_SIGNALS,
        NULL, "org.freedesktop.secrets", ROOT, SERVICE, NULL, &error);
    if (!proxy || !(s->owner = g_dbus_proxy_get_name_owner(proxy))) {
        failure(s, error);
        return &s->reply;
    }
    g_autoptr(GVariant) reply = call(s, ROOT, SERVICE, "OpenSession",
        g_variant_new("(sv)", "plain", g_variant_new_string("")), "(vo)");
    if (reply) g_variant_get_child(reply, 1, "o", &s->path);
    return &s->reply;
}

void rune_secret_close(RuneSecretSession *s) {
    if (!s) return;
    if (s->path) {
        g_autoptr(GVariant) reply = call(s, s->path, "org.freedesktop.Secret.Session", "Close", NULL, "()");
    }
    reset(s);
    g_clear_object(&s->connection);
    g_free(s->owner);
    g_free(s->path);
    g_free(s);
}

static GVariant *attributes(const char *service, const char *account) {
    GVariantBuilder b;
    g_variant_builder_init(&b, G_VARIANT_TYPE("a{ss}"));
    g_variant_builder_add(&b, "{ss}", "xdg:schema", "dev.rune.Credential");
    g_variant_builder_add(&b, "{ss}", "service", service);
    if (account) g_variant_builder_add(&b, "{ss}", "account", account);
    return g_variant_builder_end(&b);
}

const RuneSecretReply *rune_secret_search(RuneSecretSession *s, const char *service, const char *account) {
    g_autoptr(GVariant) reply = call(s, ROOT, SERVICE, "SearchItems",
        g_variant_new("(@a{ss})", attributes(service, account)), "(aoao)");
    if (reply) g_variant_get(reply, "(^ao^ao)", &s->reply.paths, &s->reply.locked);
    return &s->reply;
}

const RuneSecretReply *rune_secret_unlock(RuneSecretSession *s, const char *const *paths) {
    g_autoptr(GVariant) reply = call(s, ROOT, SERVICE, "Unlock", g_variant_new("(^ao)", paths), "(aoo)");
    if (reply) g_variant_get(reply, "(^aoo)", &s->reply.paths, &s->reply.prompt);
    return &s->reply;
}

const RuneSecretReply *rune_secret_alias(RuneSecretSession *s, const char *alias) {
    g_autoptr(GVariant) reply = call(s, ROOT, SERVICE, "ReadAlias", g_variant_new("(s)", alias), "(o)");
    if (reply) g_variant_get(reply, "(o)", &s->reply.path);
    return &s->reply;
}

const RuneSecretReply *rune_secret_collection(RuneSecretSession *s, const char *label, const char *alias) {
    GVariantBuilder props;
    g_variant_builder_init(&props, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&props, "{sv}", COLLECTION ".Label", g_variant_new_string(label));
    g_autoptr(GVariant) reply = call(s, ROOT, SERVICE, "CreateCollection",
        g_variant_new("(a{sv}s)", &props, alias), "(oo)");
    if (reply) g_variant_get(reply, "(oo)", &s->reply.path, &s->reply.prompt);
    return &s->reply;
}

// GIO may retain the input beyond a synchronous call (e.g. after a
// timeout). Give it an owned, length-delimited copy and wipe that copy
// when the last reference is gone. Transport-internal buffers belong to GIO.
static void release_payload(gpointer data) {
    GString *owned = data;
    explicit_bzero(owned->str, owned->len);
    g_string_free(owned, TRUE);
}

const RuneSecretReply *rune_secret_create(RuneSecretSession *s, const char *collection, const char *service,
                                          const char *account, const char *label, const uint8_t *bytes, size_t count) {
    GVariantBuilder props;
    g_variant_builder_init(&props, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&props, "{sv}", ITEM ".Label", g_variant_new_string(label));
    g_variant_builder_add(&props, "{sv}", ITEM ".Attributes", attributes(service, account));
    GVariant *empty = g_variant_new_fixed_array(G_VARIANT_TYPE_BYTE, NULL, 0, 1);
    GString *owned = g_string_new_len((const char *)bytes, count);
    GVariant *secret = g_variant_new_from_data(G_VARIANT_TYPE("ay"), owned->str, owned->len,
                                                TRUE, release_payload, owned);
    g_autoptr(GVariant) reply = call(s, collection, COLLECTION, "CreateItem",
        g_variant_new("(a{sv}(o@ay@ays)b)", &props, s->path, empty, secret, "application/octet-stream", TRUE), "(oo)");
    if (reply) g_variant_get(reply, "(oo)", &s->reply.path, &s->reply.prompt);
    return &s->reply;
}

static GVariant *property(RuneSecretSession *s, const char *item, const char *name, const char *type) {
    g_autoptr(GVariant) reply = call(s, item, "org.freedesktop.DBus.Properties", "Get",
        g_variant_new("(ss)", ITEM, name), "(v)");
    if (!reply) return NULL;
    GVariant *value;
    g_variant_get(reply, "(v)", &value);
    if (g_variant_is_of_type(value, G_VARIANT_TYPE(type))) return value;
    g_variant_unref(value);
    failure(s, NULL);
    return NULL;
}

const RuneSecretReply *rune_secret_modified(RuneSecretSession *s, const char *item) {
    g_autoptr(GVariant) value = property(s, item, "Modified", "t");
    if (value) s->reply.modified = g_variant_get_uint64(value);
    return &s->reply;
}

const RuneSecretReply *rune_secret_account(RuneSecretSession *s, const char *item) {
    g_autoptr(GVariant) value = property(s, item, "Attributes", "a{ss}");
    if (value && !g_variant_lookup(value, "account", "s", &s->reply.path))
        s->reply.path = g_strdup("");
    return &s->reply;
}

const RuneSecretReply *rune_secret_get(RuneSecretSession *s, const char *item) {
    g_autoptr(GVariant) reply = call(s, item, ITEM, "GetSecret", g_variant_new("(o)", s->path), "((oayays))");
    if (reply) {
        g_autoptr(GVariant) payload = g_variant_get_child_value(reply, 0);
        const char *session;
        g_variant_get_child(payload, 0, "&o", &session);
        if (g_str_equal(session, s->path)) {
            s->secret = g_variant_get_child_value(payload, 2);
            s->reply.bytes = g_variant_get_fixed_array(s->secret, &s->reply.length, 1);
        } else {
            failure(s, NULL);
        }
    }
    return &s->reply;
}

const RuneSecretReply *rune_secret_delete(RuneSecretSession *s, const char *item) {
    g_autoptr(GVariant) reply = call(s, item, ITEM, "Delete", NULL, "(o)");
    if (reply) g_variant_get(reply, "(o)", &s->reply.prompt);
    return &s->reply;
}

typedef struct {
    gboolean done;
    GVariant *result;
} PromptState;

static gboolean prompt_timeout(gpointer context) {
    PromptState *state = context;
    state->done = TRUE;
    return G_SOURCE_REMOVE;
}

static void completed(GDBusConnection *bus, const char *sender, const char *path, const char *interface,
                      const char *signal, GVariant *parameters, gpointer context) {
    (void)bus; (void)sender; (void)path; (void)interface; (void)signal;
    PromptState *state = context;
    if (state->done) return;
    state->done = TRUE;
    if (!g_variant_is_of_type(parameters, G_VARIANT_TYPE("(bv)"))) return;
    gboolean dismissed;
    g_variant_get(parameters, "(bv)", &dismissed, &state->result);
    if (dismissed) g_clear_pointer(&state->result, g_variant_unref);
}

const RuneSecretReply *rune_secret_prompt(RuneSecretSession *s, const char *path, RuneSecretPrompt result) {
    // A synchronous Credentials call can originate on the UI thread. Wait
    // only on this conversation, never on the application event loop.
    g_autoptr(GMainContext) context = g_main_context_new();
    g_main_context_push_thread_default(context);
    PromptState state = {0};
    guint token = g_dbus_connection_signal_subscribe(s->connection, s->owner, PROMPT, "Completed",
        path, NULL, G_DBUS_SIGNAL_FLAGS_NONE, completed, &state, NULL);
    g_autoptr(GVariant) begun = call(s, path, PROMPT, "Prompt", g_variant_new("(s)", ""), "()");
    if (begun) {
        GSource *timeout = g_timeout_source_new_seconds(ANSWER_TIMEOUT);
        g_source_set_callback(timeout, prompt_timeout, &state, NULL);
        g_source_attach(timeout, context);
        while (!state.done) g_main_context_iteration(context, TRUE);
        g_source_destroy(timeout);
        g_source_unref(timeout);
    }
    g_dbus_connection_signal_unsubscribe(s->connection, token);
    while (g_main_context_pending(context)) g_main_context_iteration(context, FALSE);
    g_main_context_pop_thread_default(context);
    if (begun) {
        if (!state.result) {
            s->reply.failed = 1;
            s->reply.denied = 1;
        } else if (result == RUNE_SECRET_PROMPT_UNLOCK && g_variant_is_of_type(state.result, G_VARIANT_TYPE("ao"))) {
            s->reply.paths = g_variant_dup_objv(state.result, NULL);
        } else if (result == RUNE_SECRET_PROMPT_PATH && g_variant_is_of_type(state.result, G_VARIANT_TYPE_OBJECT_PATH)) {
            s->reply.path = g_variant_dup_string(state.result, NULL);
        } else if (result != RUNE_SECRET_PROMPT_DELETE) {
            failure(s, NULL);
        }
    }
    g_clear_pointer(&state.result, g_variant_unref);
    return &s->reply;
}
#endif

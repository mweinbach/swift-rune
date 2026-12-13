#include "CRuneNotify.h"
#if defined(__linux__) && !defined(__ANDROID__)
#include <gio/gio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define SERVICE "org.freedesktop.Notifications"
#define OBJECT_PATH "/org/freedesktop/Notifications"
#define PORTAL_SERVICE "org.freedesktop.portal.Desktop"
#define PORTAL_PATH "/org/freedesktop/portal/desktop"
#define PORTAL_INTERFACE "org.freedesktop.portal.Notification"
#define PROBE_TIMEOUT_MS 2000
#define TIMEOUT_MS 3000
#define RPC_TIMEOUT_MS 5000

struct RuneNotifyLinux {
    GDBusConnection *bus;
    GMainContext *context;
    GMainLoop *loop;
    GThread *thread;
    guint signal_subscription, owner_subscription, portal_subscription;
    guint portal_owner_subscription;
    gulong closed_signal;
    int sandboxed, portal, status;
    uint32_t portal_version;
    RuneNotifyLinuxEvent event;
};

struct RuneNotifyLinuxMessage {
    char *name, *icon, *title, *body;
    GVariantBuilder hints;
    GPtrArray *actions;
    char *reply_placeholder, *reply_label;
    int32_t timeout_ms;
};

static int is_flatpak(void) {
    const char *id = getenv("FLATPAK_ID");
    if (id && *id) return 1;
    return access("/.flatpak-info", F_OK) == 0;
}

static int error_status(const char *name) {
    if (!name) return 2;
    if (!strcmp(name, "org.freedesktop.DBus.Error.AccessDenied") ||
        !strcmp(name, "org.freedesktop.DBus.Error.InteractiveAuthorizationRequired") ||
        !strcmp(name, "org.freedesktop.portal.Error.NotAllowed")) return -1;
    static const char *missing[] = {
        "ServiceUnknown", "NameHasNoOwner", "UnknownInterface", "UnknownMethod", "UnknownObject",
        "Spawn.ExecFailed", "Spawn.ForkFailed", "Spawn.ChildExited", "Spawn.ChildSignaled",
        "Spawn.Failed", "Spawn.ServiceNotFound"
    };
    static const char prefix[] = "org.freedesktop.DBus.Error.";
    if (g_str_has_prefix(name, prefix)) {
        for (size_t i = 0; i < G_N_ELEMENTS(missing); ++i)
            if (!strcmp(name + sizeof(prefix) - 1, missing[i])) return 0;
    }
    return 2;
}

static void rpc_result(RuneNotifyLinux *client, GError *error) {
    if (!error) {
        client->status = 1;
        return;
    }
    char *name = g_dbus_error_get_remote_error(error);
    client->status = error_status(name);
    g_free(name);
    g_error_free(error);
}

static uint32_t probe_portal_version(RuneNotifyLinux *client) {
    GDBusConnection *bus = client->bus;
    GError *error = NULL;
    GVariant *reply = g_dbus_connection_call_sync(bus, PORTAL_SERVICE, PORTAL_PATH,
        "org.freedesktop.DBus.Properties", "Get",
        g_variant_new("(ss)", PORTAL_INTERFACE, "version"),
        G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NONE, PROBE_TIMEOUT_MS, NULL, &error);
    rpc_result(client, error);
    if (!reply) return 0;
    GVariant *boxed = NULL;
    g_variant_get(reply, "(v)", &boxed);
    uint32_t version = 0;
    if (boxed && g_variant_is_of_type(boxed, G_VARIANT_TYPE_UINT32))
        version = g_variant_get_uint32(boxed);
    if (boxed) g_variant_unref(boxed);
    g_variant_unref(reply);
    return version;
}

static void portal_signal_received(GDBusConnection *bus, const gchar *sender, const gchar *path,
                                   const gchar *interface, const gchar *name, GVariant *parameters,
                                   gpointer user_data) {
    RuneNotifyLinux *client = user_data;
    (void)bus; (void)sender; (void)path; (void)interface;
    if (strcmp(name, "ActionInvoked") != 0 ||
        !g_variant_is_of_type(parameters, G_VARIANT_TYPE("(ssav)")))
        return;
    const char *id = NULL;
    const char *action = NULL;
    GVariant *params = NULL;
    g_variant_get(parameters, "(&s&s@av)", &id, &action, &params);
    if (params) {
        GVariantIter iter;
        GVariant *elem = NULL;
        g_variant_iter_init(&iter, params);
        while ((elem = g_variant_iter_next_value(&iter))) {
            GVariant *unboxed = g_variant_get_variant(elem);
            if (unboxed && g_variant_is_of_type(unboxed, G_VARIANT_TYPE_VARDICT)) {
                const char *token = NULL;
                if (g_variant_lookup(unboxed, "activation-token", "&s", &token) && token && *token) {
                    client->event(client, RUNE_NOTIFY_PORTAL_TOKEN, id, 0, token);
                    g_variant_unref(unboxed);
                    g_variant_unref(elem);
                    break;
                }
            }
            if (unboxed) g_variant_unref(unboxed);
            g_variant_unref(elem);
        }
        g_variant_unref(params);
    }
    client->event(client, RUNE_NOTIFY_PORTAL_ACTION, id, 0, action);
}

static void signal_received(GDBusConnection *bus, const gchar *sender, const gchar *path,
                            const gchar *interface, const gchar *name, GVariant *parameters,
                            gpointer user_data) {
    RuneNotifyLinux *client = user_data;
    guint32 number;
    const char *value;
    (void)bus; (void)path; (void)interface;
    if (!strcmp(name, "NameOwnerChanged") &&
        g_variant_is_of_type(parameters, G_VARIANT_TYPE("(sss)"))) {
        const char *service, *old_owner, *new_owner;
        g_variant_get(parameters, "(&s&s&s)", &service, &old_owner, &new_owner);
        if (!strcmp(old_owner, new_owner)) return;
        if (!strcmp(service, SERVICE))
            client->event(client, RUNE_NOTIFY_FDO_OWNER, old_owner, 0, new_owner);
        else if (!strcmp(service, PORTAL_SERVICE))
            client->event(client, RUNE_NOTIFY_PORTAL_OWNER, old_owner, 0, new_owner);
    } else if (!strcmp(name, "NotificationClosed") &&
               g_variant_is_of_type(parameters, G_VARIANT_TYPE("(uu)"))) {
        guint32 reason;
        g_variant_get(parameters, "(uu)", &number, &reason);
        client->event(client, RUNE_NOTIFY_CLOSED, sender, number, "");
    } else if (g_variant_is_of_type(parameters, G_VARIANT_TYPE("(us)"))) {
        g_variant_get(parameters, "(u&s)", &number, &value);
        if (!strcmp(name, "ActionInvoked"))
            client->event(client, RUNE_NOTIFY_ACTION, sender, number, value);
        else if (!strcmp(name, "NotificationReplied"))
            client->event(client, RUNE_NOTIFY_REPLIED, sender, number, value);
        else if (!strcmp(name, "ActivationToken"))
            client->event(client, RUNE_NOTIFY_ACTIVATION_TOKEN, sender, number, value);
    }
}

static void bus_closed(GDBusConnection *bus, gboolean remote, GError *error, gpointer data) {
    RuneNotifyLinux *client = data;
    (void)bus; (void)remote; (void)error;
    client->event(client, RUNE_NOTIFY_BUS_CLOSED, "", 0, "");
}

static gpointer run_signals(gpointer data) {
    RuneNotifyLinux *client = data;
    g_main_context_push_thread_default(client->context);
    g_main_loop_run(client->loop);
    if (client->closed_signal) g_signal_handler_disconnect(client->bus, client->closed_signal);
    if (client->portal_owner_subscription)
        g_dbus_connection_signal_unsubscribe(client->bus, client->portal_owner_subscription);
    if (client->portal_subscription)
        g_dbus_connection_signal_unsubscribe(client->bus, client->portal_subscription);
    if (client->signal_subscription)
        g_dbus_connection_signal_unsubscribe(client->bus, client->signal_subscription);
    if (client->owner_subscription)
        g_dbus_connection_signal_unsubscribe(client->bus, client->owner_subscription);
    g_main_context_pop_thread_default(client->context);
    return NULL;
}

RuneNotifyLinux *rune_notify_linux_connect(RuneNotifyLinuxEvent event) {
    gchar *address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!address) return NULL;
    /* The connection's closed signal and the notification subscriptions
     * must share the worker's main context, even without a GTK event loop. */
    GMainContext *context = g_main_context_new();
    g_main_context_push_thread_default(context);
    GDBusConnection *bus = g_dbus_connection_new_for_address_sync(address,
        G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION,
        NULL, NULL, NULL);
    g_free(address);
    if (!bus) {
        g_main_context_pop_thread_default(context);
        g_main_context_unref(context);
        return NULL;
    }
    RuneNotifyLinux *client = g_new0(RuneNotifyLinux, 1);
    client->bus = bus;
    client->event = event;
    client->context = context;
    client->loop = g_main_loop_new(context, FALSE);
    client->closed_signal = g_signal_connect(bus, "closed", G_CALLBACK(bus_closed), client);
    client->sandboxed = is_flatpak();
    /* Subscribe before probing. A daemon can start, restart or disappear
     * while the first synchronous query is still on the bus. */
    if (client->sandboxed) {
        client->portal_subscription = g_dbus_connection_signal_subscribe(bus, PORTAL_SERVICE,
            PORTAL_INTERFACE, "ActionInvoked", PORTAL_PATH, NULL, G_DBUS_SIGNAL_FLAGS_NONE,
            portal_signal_received, client, NULL);
        client->portal_owner_subscription = g_dbus_connection_signal_subscribe(bus, "org.freedesktop.DBus",
            "org.freedesktop.DBus", "NameOwnerChanged", "/org/freedesktop/DBus", PORTAL_SERVICE,
            G_DBUS_SIGNAL_FLAGS_NONE, signal_received, client, NULL);
    }
    client->signal_subscription = g_dbus_connection_signal_subscribe(bus, SERVICE, SERVICE,
        NULL, OBJECT_PATH, NULL, G_DBUS_SIGNAL_FLAGS_NONE, signal_received, client, NULL);
    client->owner_subscription = g_dbus_connection_signal_subscribe(bus, "org.freedesktop.DBus",
        "org.freedesktop.DBus", "NameOwnerChanged", "/org/freedesktop/DBus", SERVICE,
        G_DBUS_SIGNAL_FLAGS_NONE, signal_received, client, NULL);
    g_main_context_pop_thread_default(client->context);
    client->thread = g_thread_new("rune-notifications", run_signals, client);
    return client;
}

static gboolean stop_loop(gpointer data) {
    g_main_loop_quit(data);
    return G_SOURCE_REMOVE;
}

void rune_notify_linux_disconnect(RuneNotifyLinux *client) {
    if (!client) return;
    GSource *stop = g_idle_source_new();
    g_source_set_callback(stop, stop_loop, client->loop, NULL);
    g_source_attach(stop, client->context);
    g_source_unref(stop);
    g_thread_join(client->thread);
    g_main_loop_unref(client->loop);
    g_main_context_unref(client->context);
    g_dbus_connection_close_sync(client->bus, NULL, NULL);
    g_object_unref(client->bus);
    g_free(client);
}

/* The reply identifies the unique daemon connection as well as its capabilities.
   An old numeric ID cannot replace or erase a notification on a restarted server. */
static GDBusMessage *capabilities(RuneNotifyLinux *client) {
    if (!client) return NULL;
    GDBusMessage *request = g_dbus_message_new_method_call(SERVICE, OBJECT_PATH, SERVICE, "GetCapabilities");
    GDBusMessage *reply = g_dbus_connection_send_message_with_reply_sync(client->bus, request,
        G_DBUS_SEND_MESSAGE_FLAGS_NONE, TIMEOUT_MS, NULL, NULL, NULL);
    g_object_unref(request);
    client->status = reply ? error_status(g_dbus_message_get_error_name(reply)) : 2;
    if (reply && (g_dbus_message_get_message_type(reply) != G_DBUS_MESSAGE_TYPE_METHOD_RETURN ||
                  !g_dbus_message_get_sender(reply) || !g_dbus_message_get_body(reply) ||
                  !g_variant_is_of_type(g_dbus_message_get_body(reply), G_VARIANT_TYPE("(as)"))))
        g_clear_object(&reply);
    if (reply) client->status = 1;
    return reply;
}

int rune_notify_linux_connected(RuneNotifyLinux *client) {
    return client && !g_dbus_connection_is_closed(client->bus);
}

int rune_notify_linux_is_portal(RuneNotifyLinux *client) {
    return client ? client->portal : 0;
}

uint32_t rune_notify_linux_portal_version(RuneNotifyLinux *client) {
    return client ? client->portal_version : 0;
}

int rune_notify_linux_status(RuneNotifyLinux *client) {
    return rune_notify_linux_connected(client) ? client->status : 0;
}

int rune_notify_linux_probe(RuneNotifyLinux *client, int try_portal) {
    if (!rune_notify_linux_connected(client)) return 0;
    client->portal = 0;
    client->portal_version = 0;
    if (client->sandboxed && try_portal) {
        client->portal_version = probe_portal_version(client);
        /* A portal that denies access must never be bypassed via FDO. */
        if (client->status < 0) {
            client->portal = 1;
            return -1;
        }
        if (client->portal_version) {
            client->portal = 1;
            return 1;
        }
    }
    GDBusMessage *reply = capabilities(client);
    if (!reply) return client->status == -1 ? -1 : 0;
    g_object_unref(reply);
    return 1;
}

int rune_notify_linux_available(RuneNotifyLinux *client) {
    return rune_notify_linux_probe(client, 1) == 1;
}

RuneNotifyLinuxMessage *rune_notify_linux_message(const char *name, const char *desktop_entry,
    const char *icon, const char *title, const char *body, uint8_t urgency,
    int silent, const char *sound, const char *category) {
    RuneNotifyLinuxMessage *m = g_new0(RuneNotifyLinuxMessage, 1);
    m->name = g_strdup(name); m->icon = g_strdup(icon);
    m->timeout_ms = -1;
    m->title = g_strdup(title); m->body = g_strdup(body);
    m->actions = g_ptr_array_new_with_free_func(g_free);
    g_variant_builder_init(&m->hints, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&m->hints, "{sv}", "urgency", g_variant_new_byte(urgency));
    if (*desktop_entry) g_variant_builder_add(&m->hints, "{sv}", "desktop-entry", g_variant_new_string(desktop_entry));
    if (silent) g_variant_builder_add(&m->hints, "{sv}", "suppress-sound", g_variant_new_boolean(TRUE));
    if (*sound) g_variant_builder_add(&m->hints, "{sv}", "sound-name", g_variant_new_string(sound));
    if (*category) g_variant_builder_add(&m->hints, "{sv}", "category", g_variant_new_string(category));
    return m;
}

void rune_notify_linux_delivery_options(RuneNotifyLinuxMessage *m, int32_t timeout_ms, const char *group) {
    if (!m) return;
    m->timeout_ms = timeout_ms > 0 ? timeout_ms : -1;
    if (group && *group)
        g_variant_builder_add(&m->hints, "{sv}", "x-canonical-private-synchronous", g_variant_new_string(group));
}

void rune_notify_linux_image_path(RuneNotifyLinuxMessage *m, const char *path) {
    if (m && path && *path)
        g_variant_builder_add(&m->hints, "{sv}", "image-path", g_variant_new_string(path));
}

void rune_notify_linux_image_rgba(RuneNotifyLinuxMessage *m, int width, int height,
                                  const uint8_t *pixels, size_t count) {
    if (!m || !pixels || width < 1 || height < 1 || width > 4096 || height > 4096 ||
        count > 8 * 1024 * 1024 || count != (size_t)width * height * 4) return;
    GVariant *bytes = g_variant_new_fixed_array(G_VARIANT_TYPE_BYTE, pixels, count, 1);
    GVariant *image = g_variant_new("(iiibii@ay)", width, height, width * 4, TRUE, 8, 4, bytes);
    g_variant_builder_add(&m->hints, "{sv}", "image-data", image);
}

void rune_notify_linux_action(RuneNotifyLinuxMessage *m, const char *key,
                             const char *label, const char *reply_placeholder) {
    if (reply_placeholder) {
        if (m->reply_label) return; /* The inline-reply extension allows one field. */
        m->reply_label = g_strdup(label);
        m->reply_placeholder = g_strdup(reply_placeholder);
    } else {
        g_ptr_array_add(m->actions, g_strdup(key));
        g_ptr_array_add(m->actions, g_strdup(label));
    }
}

uint32_t rune_notify_linux_post(RuneNotifyLinux *client, RuneNotifyLinuxMessage *m,
    const char *prior_owner, uint32_t prior_number, char **posted_owner) {
    *posted_owner = NULL;
    GDBusMessage *reply = capabilities(client);
    if (!reply) return 0;
    const char *owner = g_dbus_message_get_sender(reply);
    GVariant *caps = g_variant_get_child_value(g_dbus_message_get_body(reply), 0);
    const char **flags = g_variant_get_strv(caps, NULL);
    GVariantBuilder actions;
    g_variant_builder_init(&actions, G_VARIANT_TYPE_STRING_ARRAY);
    if (g_strv_contains(flags, "actions")) {
        g_variant_builder_add(&actions, "s", "default");
        g_variant_builder_add(&actions, "s", "");
        for (guint i = 0; i < m->actions->len; i++)
            g_variant_builder_add(&actions, "s", (char *)g_ptr_array_index(m->actions, i));
    }
    if (m->reply_label && g_strv_contains(flags, "inline-reply")) {
        g_variant_builder_add(&actions, "s", "inline-reply");
        g_variant_builder_add(&actions, "s", m->reply_label);
        g_variant_builder_add(&m->hints, "{sv}", "x-kde-reply-placeholder-text", g_variant_new_string(m->reply_placeholder));
        g_variant_builder_add(&m->hints, "{sv}", "x-kde-reply-submit-button-text", g_variant_new_string(m->reply_label));
    }
    char *body = g_strv_contains(flags, "body-markup") ? g_markup_escape_text(m->body, -1) : g_strdup(m->body);
    guint32 replace = prior_owner && !strcmp(owner, prior_owner) ? prior_number : 0;
    GError *error = NULL;
    GVariant *response = g_dbus_connection_call_sync(client->bus, owner, OBJECT_PATH, SERVICE,
        "Notify", g_variant_new("(susss@as@a{sv}i)", m->name, replace, m->icon, m->title, body,
           g_variant_builder_end(&actions), g_variant_builder_end(&m->hints), m->timeout_ms),
        G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, TIMEOUT_MS, NULL, &error);
    rpc_result(client, error);
    guint32 number = 0;
    if (response) {
        g_variant_get(response, "(u)", &number);
        if (number) *posted_owner = g_strdup(owner);
        g_variant_unref(response);
    }
    g_free(body); g_free(flags); g_variant_unref(caps); g_object_unref(reply);
    return number;
}

int rune_notify_linux_remove(RuneNotifyLinux *client, const char *owner, uint32_t number) {
    GError *error = NULL;
    GVariant *reply = g_dbus_connection_call_sync(client->bus, owner, OBJECT_PATH, SERVICE,
        "CloseNotification", g_variant_new("(u)", number), G_VARIANT_TYPE_UNIT,
        G_DBUS_CALL_FLAGS_NO_AUTO_START, TIMEOUT_MS, NULL, &error);
    rpc_result(client, error);
    if (!reply) return 0;
    g_variant_unref(reply);
    return 1;
}

int rune_notify_linux_portal_post(RuneNotifyLinux *client, const char *id, const char *title,
    const char *body, const char *default_action, const char *const *button_labels,
    const char *const *button_actions, size_t button_count, const char *sound) {
    return rune_notify_linux_portal_post_options(client, id, title, body, default_action, button_labels,
        button_actions, button_count, sound, "normal", NULL);
}

int rune_notify_linux_portal_post_options(RuneNotifyLinux *client, const char *id, const char *title,
    const char *body, const char *default_action, const char *const *button_labels,
    const char *const *button_actions, size_t button_count, const char *sound,
    const char *priority, const char *category) {
    if (!client || !client->portal || !id || !title) return 0;
    GVariantBuilder map;
    g_variant_builder_init(&map, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&map, "{sv}", "title", g_variant_new_string(title));
    if (body && *body)
        g_variant_builder_add(&map, "{sv}", "body", g_variant_new_string(body));
    g_variant_builder_add(&map, "{sv}", "default-action",
        g_variant_new_string((default_action && *default_action) ? default_action : "default"));
    if (button_count > 0 && button_labels && button_actions) {
        GVariantBuilder buttons;
        g_variant_builder_init(&buttons, G_VARIANT_TYPE("aa{sv}"));
        for (size_t i = 0; i < button_count; i++) {
            GVariantBuilder btn;
            g_variant_builder_init(&btn, G_VARIANT_TYPE_VARDICT);
            g_variant_builder_add(&btn, "{sv}", "label",
                g_variant_new_string(button_labels[i] ? button_labels[i] : ""));
            g_variant_builder_add(&btn, "{sv}", "action",
                g_variant_new_string(button_actions[i] ? button_actions[i] : ""));
            g_variant_builder_add_value(&buttons, g_variant_builder_end(&btn));
        }
        g_variant_builder_add(&map, "{sv}", "buttons", g_variant_builder_end(&buttons));
    }
    if (priority && *priority)
        g_variant_builder_add(&map, "{sv}", "priority", g_variant_new_string(priority));
    if (category && *category)
        g_variant_builder_add(&map, "{sv}", "category", g_variant_new_string(category));
    if (sound && *sound)
        g_variant_builder_add(&map, "{sv}", "sound", g_variant_new_string(sound));
    GError *error = NULL;
    GVariant *reply = g_dbus_connection_call_sync(client->bus, PORTAL_SERVICE, PORTAL_PATH,
        PORTAL_INTERFACE, "AddNotification",
        g_variant_new("(s@a{sv})", id, g_variant_builder_end(&map)),
        G_VARIANT_TYPE_UNIT, G_DBUS_CALL_FLAGS_NONE, RPC_TIMEOUT_MS, NULL, &error);
    rpc_result(client, error);
    if (!reply) return 0;
    g_variant_unref(reply);
    return 1;
}

int rune_notify_linux_portal_remove(RuneNotifyLinux *client, const char *id) {
    if (!client || !client->portal || !id) return 0;
    GError *error = NULL;
    GVariant *reply = g_dbus_connection_call_sync(client->bus, PORTAL_SERVICE, PORTAL_PATH,
        PORTAL_INTERFACE, "RemoveNotification", g_variant_new("(s)", id), G_VARIANT_TYPE_UNIT,
        G_DBUS_CALL_FLAGS_NO_AUTO_START, RPC_TIMEOUT_MS, NULL, &error);
    rpc_result(client, error);
    if (!reply) return 0;
    g_variant_unref(reply);
    return 1;
}

void rune_notify_linux_message_free(RuneNotifyLinuxMessage *m) {
    if (!m) return;
    g_free(m->name); g_free(m->icon); g_free(m->title); g_free(m->body);
    g_free(m->reply_placeholder); g_free(m->reply_label);
    g_ptr_array_unref(m->actions); g_variant_builder_clear(&m->hints); g_free(m);
}

void rune_notify_linux_free_string(char *value) { g_free(value); }
#endif

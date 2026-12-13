#ifdef __linux__
#include "RuneLinuxDesktopSettings.h"
#include <gio/gio.h>

#define BUS "org.freedesktop.portal.Desktop"
#define PATH "/org/freedesktop/portal/desktop"
#define SETTINGS "org.freedesktop.portal.Settings"

// Explicit desktopSetting watches are independent of application windows
// and the process preference opt-out. Only the private GIO thread below
// accesses the table, the active portal owner and the read generations.
typedef struct {
    guint64 id;
    guint64 generation;
    char *group, *key;
    RuneLinuxSettingCallback callback;
} Watch;

typedef struct {
    guint64 id, generation;
    gboolean legacy;
} Read;

static struct {
    GHashTable *watches;
    GDBusConnection *bus;
    gchar *owner;
    guint64 sequence;
} worker;

static void free_watch(gpointer context) {
    Watch *w = context;
    g_free(w->group);
    g_free(w->key);
    g_free(w);
}

static void deliver(Watch *w, GVariant *v) {
    GVariant *value = g_variant_ref(v);
    while (g_variant_is_of_type(value, G_VARIANT_TYPE_VARIANT)) {
        GVariant *inner = g_variant_get_variant(value);
        g_variant_unref(value);
        value = inner;
    }
    int kind;
    gint64 i = 0;
    guint64 u = 0;
    gdouble d = 0;
    const gchar *s = NULL;
    switch (g_variant_classify(value)) {
    case G_VARIANT_CLASS_BOOLEAN: kind = RUNE_DESKTOP_BOOL; i = g_variant_get_boolean(value); break;
    case G_VARIANT_CLASS_INT16: kind = RUNE_DESKTOP_SIGNED; i = g_variant_get_int16(value); break;
    case G_VARIANT_CLASS_INT32: kind = RUNE_DESKTOP_SIGNED; i = g_variant_get_int32(value); break;
    case G_VARIANT_CLASS_INT64: kind = RUNE_DESKTOP_SIGNED; i = g_variant_get_int64(value); break;
    case G_VARIANT_CLASS_BYTE: kind = RUNE_DESKTOP_UNSIGNED; u = g_variant_get_byte(value); break;
    case G_VARIANT_CLASS_UINT16: kind = RUNE_DESKTOP_UNSIGNED; u = g_variant_get_uint16(value); break;
    case G_VARIANT_CLASS_UINT32: kind = RUNE_DESKTOP_UNSIGNED; u = g_variant_get_uint32(value); break;
    case G_VARIANT_CLASS_UINT64: kind = RUNE_DESKTOP_UNSIGNED; u = g_variant_get_uint64(value); break;
    case G_VARIANT_CLASS_DOUBLE: kind = RUNE_DESKTOP_DOUBLE; d = g_variant_get_double(value); break;
    case G_VARIANT_CLASS_STRING: kind = RUNE_DESKTOP_STRING; s = g_variant_get_string(value, NULL); break;
    default: kind = 0; break;
    }
    if (kind) w->callback(w->id, kind, i, u, d, s);
    g_variant_unref(value);
}

static void initial(Watch *w, gboolean legacy);

static void read_finished(GObject *source, GAsyncResult *result, gpointer context) {
    Read *read = context;
    GVariant *reply = g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, NULL);
    Watch *w = g_hash_table_lookup(worker.watches, &read->id);
    if (w && worker.owner && w->generation == read->generation) {
        if (reply) {
            GVariant *value = g_variant_get_child_value(reply, 0);
            deliver(w, value);
            g_variant_unref(value);
        } else if (!read->legacy) {
            // Settings.ReadOne was added in portal version 2.
            initial(w, TRUE);
        }
    }
    if (reply) g_variant_unref(reply);
    g_free(read);
}

static void initial(Watch *w, gboolean legacy) {
    if (!worker.owner) return;
    Read *read = g_new(Read, 1);
    w->generation = ++worker.sequence;
    *read = (Read){w->id, w->generation, legacy};
    g_dbus_connection_call(worker.bus, worker.owner, PATH, SETTINGS, legacy ? "Read" : "ReadOne",
                           g_variant_new("(ss)", w->group, w->key), G_VARIANT_TYPE("(v)"),
                           G_DBUS_CALL_FLAGS_NONE, 3000, NULL, read_finished, read);
}

static void changed(GDBusConnection *bus, const gchar *sender, const gchar *path,
                    const gchar *interface, const gchar *signal, GVariant *args, gpointer context) {
    (void)bus; (void)path; (void)interface; (void)signal; (void)context;
    if (!worker.owner || g_strcmp0(sender, worker.owner) ||
        !g_variant_is_of_type(args, G_VARIANT_TYPE("(ssv)"))) return;
    const char *group, *key;
    GVariant *value;
    g_variant_get(args, "(&s&sv)", &group, &key, &value);
    GHashTableIter it;
    gpointer element;
    g_hash_table_iter_init(&it, worker.watches);
    while (g_hash_table_iter_next(&it, NULL, &element)) {
        Watch *w = element;
        if (g_str_equal(group, w->group) && g_str_equal(key, w->key)) {
            // A later ReadOne reply must not undo this newer signal.
            w->generation = ++worker.sequence;
            deliver(w, value);
        }
    }
    g_variant_unref(value);
}

static void appeared(GDBusConnection *bus, const gchar *name, const gchar *owner, gpointer data) {
    (void)name; (void)data;
    worker.bus = bus;
    g_free(worker.owner);
    worker.owner = g_strdup(owner);
    GHashTableIter it;
    gpointer value;
    g_hash_table_iter_init(&it, worker.watches);
    while (g_hash_table_iter_next(&it, NULL, &value)) initial(value, FALSE);
}

static void vanished(GDBusConnection *bus, const gchar *name, gpointer data) {
    (void)bus; (void)name; (void)data;
    g_clear_pointer(&worker.owner, g_free);
    worker.bus = NULL;
}

static gboolean change_watch(gpointer context) {
    Watch *w = context;
    if (w->callback) {
        g_hash_table_replace(worker.watches, &w->id, w);
        initial(w, FALSE);
    } else {
        g_hash_table_remove(worker.watches, &w->id);
        free_watch(w);
    }
    return G_SOURCE_REMOVE;
}

static gpointer run(gpointer context) {
    g_main_context_push_thread_default(context);
    worker.watches = g_hash_table_new_full(g_int64_hash, g_int64_equal, NULL, free_watch);
    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (bus) {
        g_dbus_connection_signal_subscribe(bus, BUS, SETTINGS, "SettingChanged", PATH, NULL,
                                           G_DBUS_SIGNAL_FLAGS_NONE, changed, NULL, NULL);
        g_bus_watch_name_on_connection(bus, BUS, G_BUS_NAME_WATCHER_FLAGS_AUTO_START,
                                       appeared, vanished, NULL, NULL);
    }
    GMainLoop *loop = g_main_loop_new(context, FALSE);
    g_main_loop_run(loop);
    return NULL;
}

static GMainContext *watch_context(void) {
    static gsize once;
    if (g_once_init_enter(&once)) {
        GMainContext *context = g_main_context_new();
        GThread *thread = g_thread_try_new("rune-settings", run, context, NULL);
        if (thread) g_thread_unref(thread);
        else g_main_context_unref(context);
        // g_once requires a nonzero sentinel even when thread creation failed.
        g_once_init_leave(&once, thread ? (gsize)context : 1);
    }
    return once == 1 ? NULL : (GMainContext *)once;
}

void rune_linux_desktop_setting_watch(uint64_t id, const char *group, const char *key,
                                      RuneLinuxSettingCallback callback) {
    if (!group || !key || !callback || !g_utf8_validate(group, -1, NULL) || !g_utf8_validate(key, -1, NULL)) return;
    GMainContext *context = watch_context();
    if (!context) return;
    Watch *w = g_new0(Watch, 1);
    w->id = id; w->group = g_strdup(group); w->key = g_strdup(key); w->callback = callback;
    g_main_context_invoke(context, change_watch, w);
}

void rune_linux_desktop_setting_unwatch(uint64_t id) {
    GMainContext *context = watch_context();
    if (!context) return;
    Watch *w = g_new0(Watch, 1);
    w->id = id;
    g_main_context_invoke(context, change_watch, w);
}
#endif

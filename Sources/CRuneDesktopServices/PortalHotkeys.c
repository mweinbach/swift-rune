#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneDesktopHotkeys.h"
#include "portal_request.h"
#include <gio/gio.h>
#include <string.h>

#define PORTAL_NAME "org.freedesktop.portal.Desktop"
#define PORTAL_PATH "/org/freedesktop/portal/desktop"
#define SHORTCUTS "org.freedesktop.portal.GlobalShortcuts"
#define REQUEST "org.freedesktop.portal.Request"
#define SESSION "org.freedesktop.portal.Session"
#define RPC_TIMEOUT_MS 5000
#define CONSENT_TIMEOUT_MS 120000

typedef struct {
    GMainLoop *loop;
    GThread *thread;
    GDBusConnection *bus;
    char *owner;
    guint activated, deactivated, closed;
    GHashTable *sessions;  /* Rune id -> owned portal object path */
    GHashTable *phases;    /* Rune id -> PHASE_* flags, present only for wants_release */
    RuneHotkeySink sink;
    RuneHotkeyPhaseSink phase_sink;
    RunePortalShortcutSignal signal;
    char *app_id, *current_session;
    void *context;
} PortalHotkeys;

/* Hold-to-talk (upstream b95c7652a wayland.rs / wayland_session.rs): Activated is PRESSED,
   Deactivated is RELEASED, and a session closing while its shortcut is held synthesizes
   the release. RELEASED is reported only for bindings registered with wants_release. */
enum { PHASE_WANTS_RELEASE = 1, PHASE_ACTIVE = 2 };

/* Legacy managers only ever see presses. */
static void emit(PortalHotkeys *s, guint32 id, uint8_t phase, const char *token) {
    if (s->phase_sink) s->phase_sink(s->context, id, phase, token);
    else if (phase == RUNE_HOTKEY_PRESSED) s->sink(s->context, id, token);
}

static guint phase_flags(PortalHotkeys *s, guint32 id) {
    return GPOINTER_TO_UINT(g_hash_table_lookup(s->phases, GUINT_TO_POINTER(id)));
}

static void set_phase_flags(PortalHotkeys *s, guint32 id, guint flags) {
    if (flags) g_hash_table_insert(s->phases, GUINT_TO_POINTER(id), GUINT_TO_POINTER(flags));
    else g_hash_table_remove(s->phases, GUINT_TO_POINTER(id));
}

static int error_status(GError *error) {
    if (!error) return RUNE_HOTKEY_FAILED;
    g_autofree gchar *name = g_dbus_error_get_remote_error(error);
    if (g_strcmp0(name, "org.freedesktop.portal.Error.NotAllowed") == 0 ||
        g_strcmp0(name, "org.freedesktop.portal.Error.Cancelled") == 0)
        return RUNE_HOTKEY_DENIED;
    if (g_strcmp0(name, "org.freedesktop.portal.Error.Exist") == 0) return RUNE_HOTKEY_CONFLICT;
    if (g_strcmp0(name, "org.freedesktop.portal.Error.InvalidArgument") == 0) return RUNE_HOTKEY_INVALID;
    if (name && rune_portal_unavailable_name(name)) return RUNE_HOTKEY_UNSUPPORTED;
    if (g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_SERVICE_UNKNOWN) ||
        g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_NAME_HAS_NO_OWNER) ||
        g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_INTERFACE) ||
        g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_METHOD) ||
        g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_OBJECT)) return RUNE_HOTKEY_UNSUPPORTED;
    return RUNE_HOTKEY_FAILED;
}

static char *preferred_trigger(uint8_t mods, const char *key) {
    static const struct { const char *key, *symbol; } named[] = {
        {"escape","Escape"}, {"enter","Return"}, {"space","space"}, {"tab","Tab"},
        {"backspace","BackSpace"}, {"delete","Delete"}, {"insert","Insert"}, {"home","Home"},
        {"end","End"}, {"pageup","Prior"}, {"pagedown","Next"}, {"left","Left"}, {"right","Right"},
        {"up","Up"}, {"down","Down"}, {"minus","minus"}, {"equal","equal"}, {"comma","comma"},
        {"period","period"}, {"slash","slash"}, {"semicolon","semicolon"}, {"quote","apostrophe"},
        {"bracketleft","bracketleft"}, {"bracketright","bracketright"}, {"backslash","backslash"},
        {"backquote","grave"}, {"printscreen","Print"}
    };
    if (!key || (mods & ~15)) return NULL;
    char function[4];
    const char *symbol = NULL;
    if (key[0] && !key[1] && (g_ascii_islower(key[0]) || g_ascii_isdigit(key[0]))) {
        symbol = key;
    } else if (key[0] == 'f' && g_ascii_isdigit(key[1]) && key[1] != '0') {
        guint64 number;
        if (g_ascii_string_to_unsigned(key + 1, 10, 1, 24, &number, NULL)) {
            g_snprintf(function, sizeof function, "F%u", (unsigned)number);
            symbol = function;
        }
    } else {
        for (size_t i = 0; i < G_N_ELEMENTS(named); ++i) {
            if (g_str_equal(key, named[i].key)) { symbol = named[i].symbol; break; }
        }
    }
    if (!symbol) return NULL;
    return g_strconcat(mods & 1 ? "CTRL+" : "", mods & 2 ? "ALT+" : "",
                       mods & 4 ? "SHIFT+" : "", mods & 8 ? "LOGO+" : "", symbol, NULL);
}

static int close_object(PortalHotkeys *s, const char *path, const char *interface) {
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) result = g_dbus_connection_call_sync(s->bus, s->owner, path, interface,
        "Close", NULL, G_VARIANT_TYPE_UNIT, G_DBUS_CALL_FLAGS_NO_AUTO_START, RPC_TIMEOUT_MS, NULL, &error);
    // A session or portal process which already disappeared also releases the binding.
    if (result || g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_OBJECT) ||
        g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_NAME_HAS_NO_OWNER) ||
        g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_SERVICE_UNKNOWN) ||
        g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CLOSED) ||
        g_dbus_connection_is_closed(s->bus))
        return RUNE_HOTKEY_OK;
    // A manager that vanishes after the bus forwards Close can produce NoReply
    // instead of NameHasNoOwner. Confirm loss of that unique owner before
    // forgetting a binding. A negative reply from a live portal is still real.
    if (g_error_matches(error, G_DBUS_ERROR, G_DBUS_ERROR_NO_REPLY)) {
        g_autoptr(GVariant) reply = g_dbus_connection_call_sync(s->bus, "org.freedesktop.DBus",
            "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner",
            g_variant_new("(s)", s->owner), G_VARIANT_TYPE("(b)"),
            G_DBUS_CALL_FLAGS_NO_AUTO_START, RPC_TIMEOUT_MS, NULL, NULL);
        if (reply) {
            gboolean alive = TRUE;
            g_variant_get(reply, "(b)", &alive);
            if (!alive) return RUNE_HOTKEY_OK;
        }
    }
    return error_status(error);
}

static int request(PortalHotkeys *s, const char *method, const char *token, GVariant *body,
                   GVariant **values) {
    g_autoptr(GError) error = NULL;
    guint status = G_MAXUINT;
    RunePortalResult result = rune_portal_request(s->bus, s->owner, SHORTCUTS, method, token, body,
        NULL, RPC_TIMEOUT_MS, CONSENT_TIMEOUT_MS, NULL, &status, values, &error);
    if (result == RUNE_PORTAL_UNAVAILABLE) return RUNE_HOTKEY_UNSUPPORTED;
    if (result != RUNE_PORTAL_RESPONSE) return error_status(error);
    if (status != 0) g_clear_pointer(values, g_variant_unref);
    return status == 0 ? RUNE_HOTKEY_OK : status == 1 ? RUNE_HOTKEY_DENIED : RUNE_HOTKEY_FAILED;
}

static int bind_set(PortalHotkeys *s, RunePortalShortcutItem *items, size_t count, char **path) {
    if (!count || s->current_session) return RUNE_HOTKEY_CONFLICT;
    g_autoptr(GHashTable) members = g_hash_table_new(g_str_hash, g_str_equal);
    for (size_t i = 0; i < count; ++i) {
        RunePortalShortcutItem *item = items + i;
        item->bound = 0;
        if (!item->key || !*item->key || !item->description || !item->preferred_trigger ||
            !g_utf8_validate(item->key, -1, NULL) || !g_utf8_validate(item->description, -1, NULL) ||
            !g_utf8_validate(item->preferred_trigger, -1, NULL)) return RUNE_HOTKEY_INVALID;
        if (!g_hash_table_insert(members, (gpointer)item->key, item)) return RUNE_HOTKEY_CONFLICT;
    }
    g_autofree char *create = rune_portal_token("shortcuts_create");
    GVariantBuilder options;
    g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&options, "{sv}", "handle_token", g_variant_new_string(create));
    g_variant_builder_add(&options, "{sv}", "session_handle_token", g_variant_new_string(create));
    g_autoptr(GVariant) created = NULL;
    int status = request(s, "CreateSession", create, g_variant_new("(a{sv})", &options), &created);
    if (status != RUNE_HOTKEY_OK) return status;
    const char *session = NULL;
    /* The portal specifies a string here for compatibility with historical implementations. */
    if (!g_variant_lookup(created, "session_handle", "&s", &session) &&
        !g_variant_lookup(created, "session_handle", "&o", &session)) return RUNE_HOTKEY_FAILED;
    if (!g_variant_is_object_path(session)) return RUNE_HOTKEY_FAILED;

    g_autofree char *bind = rune_portal_token("shortcuts_bind");
    GVariantBuilder shortcuts;
    g_variant_builder_init(&shortcuts, G_VARIANT_TYPE("a(sa{sv})"));
    for (size_t i = 0; i < count; ++i) {
        GVariantBuilder properties;
        g_variant_builder_init(&properties, G_VARIANT_TYPE_VARDICT);
        g_variant_builder_add(&properties, "{sv}", "description", g_variant_new_string(items[i].description));
        g_variant_builder_add(&properties, "{sv}", "preferred_trigger", g_variant_new_string(items[i].preferred_trigger));
        g_variant_builder_add(&shortcuts, "(sa{sv})", items[i].key, &properties);
    }
    g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&options, "{sv}", "handle_token", g_variant_new_string(bind));

    g_autoptr(GVariant) bound = NULL;
    status = request(s, "BindShortcuts", bind, g_variant_new("(oa(sa{sv})sa{sv})",
                     session, &shortcuts, "", &options), &bound);
    if (status != RUNE_HOTKEY_OK) {
        close_object(s, session, SESSION);
        return status;
    }
    /* The portal may accept just part of the set. Do not publish omitted ids. */
    g_autoptr(GVariant) bindings = g_variant_lookup_value(bound, "shortcuts", G_VARIANT_TYPE("a(sa{sv})"));
    if (bindings) {
        GVariantIter iter;
        g_variant_iter_init(&iter, bindings);
        const char *name;
        while (g_variant_iter_next(&iter, "(&sa{sv})", &name, NULL)) {
            RunePortalShortcutItem *item = g_hash_table_lookup(members, name);
            if (item) item->bound = 1;
        }
    }
    *path = g_strdup(session);
    return RUNE_HOTKEY_OK;
}

static int bind_shortcut(PortalHotkeys *s, guint32 id, const char *trigger) {
    if (g_hash_table_contains(s->sessions, GUINT_TO_POINTER(id))) return RUNE_HOTKEY_CONFLICT;
    g_autofree char *description = g_strconcat("Shortcut ", trigger, NULL);
    char key[11];
    g_snprintf(key, sizeof key, "%u", id);
    RunePortalShortcutItem item = {key, description, trigger, 0};
    g_autofree char *session = NULL;
    int status = bind_set(s, &item, 1, &session);
    if (status != RUNE_HOTKEY_OK) return status;
    if (!item.bound) {
        close_object(s, session, SESSION);
        return RUNE_HOTKEY_DENIED;
    }
    g_hash_table_insert(s->sessions, GUINT_TO_POINTER(id), g_steal_pointer(&session));
    return RUNE_HOTKEY_OK;
}

static void on_activated(GDBusConnection *bus, const char *sender, const char *path,
                         const char *interface, const char *signal, GVariant *args, gpointer data) {
    (void)bus; (void)sender; (void)path; (void)interface; (void)signal;
    if (!g_variant_is_of_type(args, G_VARIANT_TYPE("(osta{sv})"))) return;
    PortalHotkeys *s = data;
    const char *session, *key, *token = NULL;
    guint64 id, timestamp;
    g_autoptr(GVariant) options = NULL;
    g_variant_get(args, "(&o&st@a{sv})", &session, &key, &timestamp, &options);
    g_variant_lookup(options, "activation_token", "&s", &token);
    if (s->signal) {
        s->signal(s->context, session, key, RUNE_HOTKEY_PRESSED, token);
        return;
    }
    if (!g_ascii_string_to_unsigned(key, 10, 0, G_MAXUINT32, &id, NULL) ||
        g_strcmp0(session, g_hash_table_lookup(s->sessions, GUINT_TO_POINTER((guint)id))) != 0) return;

    guint flags = phase_flags(s, (guint32)id);
    if (flags & PHASE_WANTS_RELEASE) set_phase_flags(s, (guint32)id, flags | PHASE_ACTIVE);
    emit(s, (uint32_t)id, RUNE_HOTKEY_PRESSED, token);
}

static void on_deactivated(GDBusConnection *bus, const char *sender, const char *path,
                           const char *interface, const char *signal, GVariant *args, gpointer data) {
    (void)bus; (void)sender; (void)path; (void)interface; (void)signal;
    if (!g_variant_is_of_type(args, G_VARIANT_TYPE("(osta{sv})"))) return;
    PortalHotkeys *s = data;
    const char *session, *key;
    guint64 id, timestamp;
    g_autoptr(GVariant) options = NULL;
    g_variant_get(args, "(&o&st@a{sv})", &session, &key, &timestamp, &options);
    if (s->signal) {
        s->signal(s->context, session, key, RUNE_HOTKEY_RELEASED, NULL);
        return;
    }
    if (!g_ascii_string_to_unsigned(key, 10, 0, G_MAXUINT32, &id, NULL) ||
        g_strcmp0(session, g_hash_table_lookup(s->sessions, GUINT_TO_POINTER((guint)id))) != 0) return;
    guint flags = phase_flags(s, (guint32)id);
    if (!(flags & PHASE_WANTS_RELEASE)) return;
    set_phase_flags(s, (guint32)id, flags & ~(guint)PHASE_ACTIVE);
    emit(s, (uint32_t)id, RUNE_HOTKEY_RELEASED, NULL);
}

static void on_session_closed(GDBusConnection *bus, const char *sender, const char *path,
                              const char *interface, const char *signal, GVariant *args, gpointer data) {
    (void)bus; (void)sender; (void)interface; (void)signal; (void)args;
    PortalHotkeys *s = data;
    if (s->signal) {
        if (g_strcmp0(s->current_session, path) == 0) g_clear_pointer(&s->current_session, g_free);
        s->signal(s->context, path, NULL, 0, NULL);
        return;
    }
    GHashTableIter iter;
    gpointer key, session;
    gboolean release = FALSE;
    guint32 id = 0;
    g_hash_table_iter_init(&iter, s->sessions);
    while (g_hash_table_iter_next(&iter, &key, &session)) {
        if (g_strcmp0(path, session) == 0) {
            // Retain the public ID so its eventual unregister still succeeds.
            g_hash_table_iter_replace(&iter, NULL);
            id = GPOINTER_TO_UINT(key);
            guint flags = phase_flags(s, id);
            if (flags & PHASE_ACTIVE) {
                set_phase_flags(s, id, flags & ~(guint)PHASE_ACTIVE);
                release = TRUE;
            }
            break;
        }
    }
    // A held shortcut whose session vanished will never see its Deactivated.
    if (release) emit(s, id, RUNE_HOTKEY_RELEASED, NULL);
}

static int connect_portal(PortalHotkeys *s) {
    s->bus = rune_portal_open_session(g_main_loop_get_context(s->loop), RPC_TIMEOUT_MS, NULL);
    if (!s->bus) return RUNE_HOTKEY_UNSUPPORTED;
    g_dbus_connection_set_exit_on_close(s->bus, FALSE);
    if (s->app_id) rune_portal_register(s->bus, s->app_id, RPC_TIMEOUT_MS, NULL);
    /* Get(version) also attempts normal D-Bus service activation. */
    g_autoptr(GVariant) result = g_dbus_connection_call_sync(s->bus, PORTAL_NAME, PORTAL_PATH,
        "org.freedesktop.DBus.Properties", "Get", g_variant_new("(ss)", SHORTCUTS, "version"),
        G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NONE, RPC_TIMEOUT_MS, NULL, NULL);
    if (!result) return RUNE_HOTKEY_UNSUPPORTED;
    g_autoptr(GVariant) version = NULL;
    g_variant_get(result, "(v)", &version);
    if (!g_variant_is_of_type(version, G_VARIANT_TYPE_UINT32) || g_variant_get_uint32(version) < 1)
        return RUNE_HOTKEY_UNSUPPORTED;
    g_autoptr(GVariant) owner = g_dbus_connection_call_sync(s->bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
        "org.freedesktop.DBus", "GetNameOwner", g_variant_new("(s)", PORTAL_NAME),
        G_VARIANT_TYPE("(s)"), G_DBUS_CALL_FLAGS_NONE, RPC_TIMEOUT_MS, NULL, NULL);
    if (!owner) return RUNE_HOTKEY_UNSUPPORTED;
    g_variant_get(owner, "(s)", &s->owner);
    s->activated = g_dbus_connection_signal_subscribe(s->bus, s->owner, SHORTCUTS, "Activated", PORTAL_PATH,
        NULL, G_DBUS_SIGNAL_FLAGS_NONE, on_activated, s, NULL);
    s->deactivated = g_dbus_connection_signal_subscribe(s->bus, s->owner, SHORTCUTS, "Deactivated", PORTAL_PATH,
        NULL, G_DBUS_SIGNAL_FLAGS_NONE, on_deactivated, s, NULL);
    s->closed = g_dbus_connection_signal_subscribe(s->bus, s->owner, SESSION, "Closed", NULL,
        NULL, G_DBUS_SIGNAL_FLAGS_NONE, on_session_closed, s, NULL);
    return RUNE_HOTKEY_OK;
}

typedef enum { OPEN, BIND, UNBIND, BIND_SET, CLOSE_SET, STOP } Operation;
typedef struct {
    PortalHotkeys *s;
    Operation op;
    guint32 id;
    const char *trigger;
    gboolean wants_release;
    GAsyncQueue *reply;
    RunePortalShortcutItem *items;
    size_t count;
    char **session;
} Command;

static gboolean execute(gpointer data) {
    Command *cmd = data;
    PortalHotkeys *s = cmd->s;
    int status = RUNE_HOTKEY_OK;
    switch (cmd->op) {
    case OPEN: status = connect_portal(s); break;
    case BIND:
        status = bind_shortcut(s, cmd->id, cmd->trigger);
        if (status == RUNE_HOTKEY_OK) set_phase_flags(s, cmd->id, cmd->wants_release ? PHASE_WANTS_RELEASE : 0);
        break;
    case UNBIND: {
        gpointer path;
        if (!g_hash_table_lookup_extended(s->sessions, GUINT_TO_POINTER(cmd->id), NULL, &path))
            status = RUNE_HOTKEY_UNKNOWN_ID;
        else if (path)
            status = close_object(s, path, SESSION);
        if (status == RUNE_HOTKEY_OK) {
            g_hash_table_remove(s->sessions, GUINT_TO_POINTER(cmd->id));
            set_phase_flags(s, cmd->id, 0);
        }
        break;
    }
    case BIND_SET:
        status = bind_set(s, cmd->items, cmd->count, cmd->session);
        if (status == RUNE_HOTKEY_OK) s->current_session = g_strdup(*cmd->session);
        break;
    case CLOSE_SET:
        if (s->current_session && g_str_equal(s->current_session, cmd->trigger)) {
            close_object(s, s->current_session, SESSION);
            g_clear_pointer(&s->current_session, g_free);
        }
        break;
    case STOP:
        if (s->current_session) close_object(s, s->current_session, SESSION);
        if (s->activated) g_dbus_connection_signal_unsubscribe(s->bus, s->activated);
        if (s->deactivated) g_dbus_connection_signal_unsubscribe(s->bus, s->deactivated);
        if (s->closed) g_dbus_connection_signal_unsubscribe(s->bus, s->closed);
        GHashTableIter iter;
        gpointer path;
        g_hash_table_iter_init(&iter, s->sessions);
        while (g_hash_table_iter_next(&iter, NULL, &path)) {
            if (path) close_object(s, path, SESSION);
        }
        g_main_loop_quit(s->loop);
        break;
    }
    g_async_queue_push(cmd->reply, GINT_TO_POINTER(status + 1));
    return G_SOURCE_REMOVE;
}

static int run_command(PortalHotkeys *s, Operation op, guint32 id, const char *trigger, gboolean wants_release) {
    g_autoptr(GAsyncQueue) queue = g_async_queue_new();
    Command command = {.s = s, .op = op, .id = id, .trigger = trigger, .wants_release = wants_release, .reply = queue};
    g_main_context_invoke(g_main_loop_get_context(s->loop), execute, &command);
    return GPOINTER_TO_INT(g_async_queue_pop(queue)) - 1;
}

static gpointer run_portal(gpointer data) {
    PortalHotkeys *s = data;
    GMainContext *context = g_main_loop_get_context(s->loop);
    g_main_context_push_thread_default(context);
    g_main_loop_run(s->loop);
    if (s->bus) g_dbus_connection_close_sync(s->bus, NULL, NULL);
    g_clear_object(&s->bus);
    g_main_context_pop_thread_default(context);
    return NULL;
}

static void *open_portal(RuneHotkeySink sink, RuneHotkeyPhaseSink phase_sink,
                         RunePortalShortcutSignal signal, void *context, const char *app_id, int *status) {
    if (status) *status = RUNE_HOTKEY_FAILED;
    if (!sink && !phase_sink && !signal) return NULL;
    PortalHotkeys *s = g_new0(PortalHotkeys, 1);
    s->sink = sink;
    s->phase_sink = phase_sink;
    s->signal = signal;
    s->app_id = g_strdup(app_id);
    s->context = context;
    s->sessions = g_hash_table_new_full(g_direct_hash, g_direct_equal, NULL, g_free);
    s->phases = g_hash_table_new(g_direct_hash, g_direct_equal);
    g_autoptr(GMainContext) dispatch = g_main_context_new();
    s->loop = g_main_loop_new(dispatch, FALSE);
    s->thread = g_thread_try_new("rune-shortcuts", run_portal, s, NULL);
    int opened = s->thread ? run_command(s, OPEN, 0, NULL, FALSE) : RUNE_HOTKEY_FAILED;
    if (status) *status = opened;
    if (opened != RUNE_HOTKEY_OK) { rune_portal_hotkeys_close(s); return NULL; }
    return s;
}

void *rune_portal_hotkeys_open(RuneHotkeySink sink, void *context, int *status) {
    if (!sink) {
        if (status) *status = RUNE_HOTKEY_FAILED;
        return NULL;
    }
    return open_portal(sink, NULL, NULL, context, NULL, status);
}

void *rune_portal_hotkeys_open_phased(RuneHotkeyPhaseSink sink, void *context, int *status) {
    if (!sink) {
        if (status) *status = RUNE_HOTKEY_FAILED;
        return NULL;
    }
    return open_portal(NULL, sink, NULL, context, NULL, status);
}

void *rune_portal_hotkeys_open_set(RunePortalShortcutSignal signal, void *context, const char *app_id, int *status) {
    return open_portal(NULL, NULL, signal, context, app_id, status);
}

int rune_portal_hotkeys_bind_set(void *manager, RunePortalShortcutItem *items, size_t count, char **session) {
    PortalHotkeys *s = manager;
    if (!s || !s->signal || !session || !items || !count) return RUNE_HOTKEY_INVALID;
    *session = NULL;
    g_autoptr(GAsyncQueue) queue = g_async_queue_new();
    Command cmd = {.s = s, .op = BIND_SET, .reply = queue, .items = items, .count = count, .session = session};
    g_main_context_invoke(g_main_loop_get_context(s->loop), execute, &cmd);
    return GPOINTER_TO_INT(g_async_queue_pop(queue)) - 1;
}

void rune_portal_hotkeys_close_set(void *manager, const char *session) {
    PortalHotkeys *s = manager;
    if (s && s->signal && session) run_command(s, CLOSE_SET, 0, session, FALSE);
}

void rune_portal_hotkeys_free(char *session) { g_free(session); }

int rune_portal_hotkeys_register_ex(void *manager, uint32_t id, uint8_t mods, const char *name, uint8_t wants_release) {
    if (!manager) return RUNE_HOTKEY_UNSUPPORTED;
    g_autofree char *trigger = preferred_trigger(mods, name);
    return trigger ? run_command(manager, BIND, id, trigger, wants_release != 0) : RUNE_HOTKEY_INVALID;
}

int rune_portal_hotkeys_register(void *manager, uint32_t id, uint8_t mods, const char *name) {
    return rune_portal_hotkeys_register_ex(manager, id, mods, name, 0);
}

/* The portal only reports bound shortcuts; raw modifier keys are not observable. */
int rune_portal_hotkeys_set_modifier_sink(void *manager, RuneHotkeyModifierSink sink, void *context) {
    (void)context;
    if (!manager) return RUNE_HOTKEY_FAILED;
    return sink ? RUNE_HOTKEY_UNSUPPORTED : RUNE_HOTKEY_OK;
}

int rune_portal_hotkeys_unregister(void *manager, uint32_t id) {
    return manager ? run_command(manager, UNBIND, id, NULL, FALSE) : RUNE_HOTKEY_UNKNOWN_ID;
}

void rune_portal_hotkeys_close(void *manager) {
    PortalHotkeys *s = manager;
    if (!s) return;
    if (s->thread) {
        run_command(s, STOP, 0, NULL, FALSE);
        g_thread_join(s->thread);
    }
    g_main_loop_unref(s->loop);
    g_hash_table_unref(s->sessions);
    g_hash_table_unref(s->phases);
    g_free(s->app_id);
    g_free(s->current_session);
    g_free(s->owner);
    g_free(s);
}
#endif

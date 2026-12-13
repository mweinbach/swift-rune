#ifdef __linux__
#include "RuneLinuxSleepHold.h"
#include <gio/gio.h>
#include <unistd.h>

#define RPC_TIMEOUT_MS 5000
#define PORTAL "org.freedesktop.portal.Desktop"
#define PORTAL_PATH "/org/freedesktop/portal/desktop"
#define SCREENSAVER "org.freedesktop.ScreenSaver"

struct RuneLinuxSleepHold {
    int fd;
    GDBusConnection *session;
    const char *screen_path;
    guint32 cookie;
    char *request;
};

// Each active hold owns its private bus connection. Closing it also drops
// any pending request if a reply times out or the service disappears.
static GDBusConnection *connect_bus(GBusType bus) {
    char *address = g_dbus_address_get_for_bus_sync(bus, NULL, NULL);
    if (!address) return NULL;
    GDBusConnection *conn = g_dbus_connection_new_for_address_sync(address,
        G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION,
        NULL, NULL, NULL);
    g_free(address);
    return conn;
}

static int inhibit_system(const char *app, const char *reason) {
    GDBusConnection *connection = connect_bus(G_BUS_TYPE_SYSTEM);
    if (!connection) return -1;
    GUnixFDList *fds = NULL;
    GVariant *reply = g_dbus_connection_call_with_unix_fd_list_sync(connection,
        "org.freedesktop.login1", "/org/freedesktop/login1", "org.freedesktop.login1.Manager",
        "Inhibit", g_variant_new("(ssss)", "sleep", app, reason, "block"), G_VARIANT_TYPE("(h)"),
        G_DBUS_CALL_FLAGS_NONE, RPC_TIMEOUT_MS, NULL, &fds, NULL, NULL);
    int fd = -1;
    if (reply && fds) {
        gint32 index;
        g_variant_get(reply, "(h)", &index);
        if (index >= 0 && index < g_unix_fd_list_get_length(fds)) {
            fd = g_unix_fd_list_get(fds, index, NULL);
        }
    }
    g_clear_pointer(&reply, g_variant_unref);
    g_clear_object(&fds);
    g_object_unref(connection);
    return fd;
}

static bool inhibit_display(RuneLinuxSleepHold *hold, const char *app, const char *reason) {
    const char *paths[] = {"/org/freedesktop/ScreenSaver", "/ScreenSaver"};
    for (unsigned i = 0; i < G_N_ELEMENTS(paths); i++) {
        GVariant *reply = g_dbus_connection_call_sync(hold->session, SCREENSAVER, paths[i], SCREENSAVER,
            "Inhibit", g_variant_new("(ss)", app, reason), G_VARIANT_TYPE("(u)"),
            G_DBUS_CALL_FLAGS_NONE, RPC_TIMEOUT_MS, NULL, NULL);
        if (reply) {
            g_variant_get(reply, "(u)", &hold->cookie);
            g_variant_unref(reply);
            hold->screen_path = paths[i];
            return true;
        }
    }
    return false;
}

static bool inhibit_portal(RuneLinuxSleepHold *hold, bool display, const char *reason) {
    static gint sequence;
    char token[64];
    g_snprintf(token, sizeof(token), "rune_inhibit_%u_%u", (unsigned)getpid(),
               (unsigned)g_atomic_int_add(&sequence, 1));
    GVariantBuilder options;
    g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&options, "{sv}", "handle_token", g_variant_new_string(token));
    g_variant_builder_add(&options, "{sv}", "reason", g_variant_new_string(reason));
    // Prevent suspend for both scopes, plus idle for a display hold.
    guint32 flags = display ? (4u | 8u) : 4u;
    GVariant *reply = g_dbus_connection_call_sync(hold->session, PORTAL, PORTAL_PATH,
        "org.freedesktop.portal.Inhibit", "Inhibit", g_variant_new("(sua{sv})", "", flags, &options),
        G_VARIANT_TYPE("(o)"), G_DBUS_CALL_FLAGS_NONE, RPC_TIMEOUT_MS, NULL, NULL);
    if (!reply) return false;
    g_variant_get(reply, "(o)", &hold->request);
    g_variant_unref(reply);
    return true;
}

RuneLinuxSleepHold *rune_linux_sleep_hold_acquire(bool display, const char *app, const char *reason) {
    if (!app || !reason || !g_utf8_validate(app, -1, NULL) || !g_utf8_validate(reason, -1, NULL)) return NULL;
    RuneLinuxSleepHold *hold = g_new0(RuneLinuxSleepHold, 1);
    hold->fd = display ? -1 : inhibit_system(app, reason);
    if (hold->fd >= 0) return hold;
    hold->session = connect_bus(G_BUS_TYPE_SESSION);
    if (hold->session && ((display && inhibit_display(hold, app, reason)) ||
                           inhibit_portal(hold, display, reason))) return hold;
    rune_linux_sleep_hold_release(hold);
    return NULL;
}

void rune_linux_sleep_hold_release(RuneLinuxSleepHold *hold) {
    if (!hold) return;
    if (hold->fd >= 0) close(hold->fd);
    GVariant *reply = NULL;
    if (hold->screen_path) {
        reply = g_dbus_connection_call_sync(hold->session, SCREENSAVER, hold->screen_path, SCREENSAVER,
            "UnInhibit", g_variant_new("(u)", hold->cookie), G_VARIANT_TYPE_UNIT,
            G_DBUS_CALL_FLAGS_NONE, RPC_TIMEOUT_MS, NULL, NULL);
    } else if (hold->request) {
        reply = g_dbus_connection_call_sync(hold->session, PORTAL, hold->request,
            "org.freedesktop.portal.Request", "Close", NULL, G_VARIANT_TYPE_UNIT,
            G_DBUS_CALL_FLAGS_NONE, RPC_TIMEOUT_MS, NULL, NULL);
    }
    g_clear_pointer(&reply, g_variant_unref);
    g_free(hold->request);
    g_clear_object(&hold->session);
    g_free(hold);
}
#endif

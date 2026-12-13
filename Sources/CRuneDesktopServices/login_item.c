#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneDesktopServices.h"
#include "portal_request.h"

#define RPC_TIMEOUT_MS 15000

static int request(GDBusConnection *bus, const char *app_id, gboolean enabled,
                   const char *const *argv, char **diagnostic) {
    rune_portal_register(bus, app_id, RPC_TIMEOUT_MS, NULL);
    g_autofree char *token = rune_portal_token("login_item");
    GVariantBuilder options;
    g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&options, "{sv}", "handle_token", g_variant_new_string(token));
    g_variant_builder_add(&options, "{sv}", "autostart", g_variant_new_boolean(enabled));
    g_variant_builder_add(&options, "{sv}", "background", g_variant_new_boolean(enabled));
    g_variant_builder_add(&options, "{sv}", "dbus-activatable", g_variant_new_boolean(FALSE));
    if (enabled && argv && argv[0])
        g_variant_builder_add(&options, "{sv}", "commandline", g_variant_new_strv(argv, -1));

    /* Keep an interactive consent dialog open until the user responds. */
    guint code = G_MAXUINT;
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) values = NULL;
    RunePortalResult result = rune_portal_request(bus, RUNE_PORTAL_NAME,
        "org.freedesktop.portal.Background", "RequestBackground", token,
        g_variant_new("(sa{sv})", "", &options), NULL, RPC_TIMEOUT_MS, 0, NULL, &code, &values, &error);
    switch (result) {
    case RUNE_PORTAL_RESPONSE:
        if (code == 0) {
            gboolean autostart;
            if (g_variant_lookup(values, "autostart", "b", &autostart)) return autostart != FALSE;
            return enabled;
        }
        if (code != 1) {
            *diagnostic = g_strdup_printf("background portal returned response %u", code);
            return -1;
        }
        G_GNUC_FALLTHROUGH;
    case RUNE_PORTAL_CANCELLED:
        *diagnostic = g_strdup("background portal request was cancelled");
        return -3;
    case RUNE_PORTAL_UNAVAILABLE:
        *diagnostic = g_strdup("XDG Background portal is unavailable");
        return -2;
    case RUNE_PORTAL_TIMED_OUT:
        *diagnostic = g_strdup("background portal timed out");
        return -1;
    case RUNE_PORTAL_DISCONNECTED:
        *diagnostic = g_strdup("background portal disconnected before replying");
        return -1;
    case RUNE_PORTAL_ERROR:
        *diagnostic = g_strdup_printf("background portal: %s", error ? error->message : "invalid response");
        return -1;
    }
    return -1;
}

int rune_linux_login_item(const char *app_id, int enabled, const char *const *argv, char **diagnostic) {
    g_autoptr(GMainContext) context = g_main_context_new();
    g_main_context_push_thread_default(context);
    g_autoptr(GError) error = NULL;
    g_autoptr(GDBusConnection) bus = rune_portal_open_session(context, RPC_TIMEOUT_MS, &error);
    int status;
    char *reason = NULL;
    if (bus) {
        g_dbus_connection_set_exit_on_close(bus, FALSE);
        status = request(bus, app_id, enabled != 0, argv, &reason);
        g_dbus_connection_close_sync(bus, NULL, NULL);
    } else if (g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CANCELLED)) {
        status = -1;
        reason = g_strdup("session bus timed out");
    } else {
        status = -2;
        reason = g_strdup_printf("session bus unavailable: %s", error ? error->message : "cannot connect");
    }
    g_main_context_pop_thread_default(context);
    if (diagnostic) *diagnostic = reason;
    else g_free(reason);
    return status;
}

void rune_login_item_free(char *diagnostic) { g_free(diagnostic); }
#endif

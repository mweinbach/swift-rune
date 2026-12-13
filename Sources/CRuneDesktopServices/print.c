#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneDesktopServices.h"
#include "portal_request.h"

#define PRINT_API "org.freedesktop.portal.Print"
#define PRINT_RPC_MS 30000

static void add_string(GVariantBuilder *dict, const char *name, const char *value) {
    g_variant_builder_add(dict, "{sv}", name, g_variant_new_string(value));
}

static void add_mm(GVariantBuilder *dict, const char *name, double value) {
    g_variant_builder_add(dict, "{sv}", name, g_variant_new_double(value));
}

static void init_options(GVariantBuilder *options, const char *token) {
    g_variant_builder_init(options, G_VARIANT_TYPE_VARDICT);
    add_string(options, "handle_token", token);
    g_variant_builder_add(options, "{sv}", "modal", g_variant_new_boolean(TRUE));
}

/* Unavailability alone allows a CLI fallback. Never spool a second copy if
   the user cancelled, a response was lost or the print operation failed. */
static int request(GDBusConnection *bus, const char *method, const char *token,
                   GVariant *args, GUnixFDList *files, guint *status, GVariant **values,
                   char **diagnostic) {
    g_autoptr(GError) error = NULL;
    RunePortalResult result = rune_portal_request(bus, RUNE_PORTAL_NAME, PRINT_API,
        method, token, args, files, PRINT_RPC_MS, 0, NULL, status, values, &error);
    switch (result) {
    case RUNE_PORTAL_RESPONSE:
        return 1;
    case RUNE_PORTAL_UNAVAILABLE:
        return 0;
    case RUNE_PORTAL_CANCELLED:
        *status = 1;
        return 1;
    case RUNE_PORTAL_TIMED_OUT:
        *diagnostic = g_strdup_printf("XDG Print portal %s timed out", method);
        break;
    case RUNE_PORTAL_DISCONNECTED:
        *diagnostic = g_strdup("XDG Print portal disconnected");
        break;
    case RUNE_PORTAL_ERROR:
        *diagnostic = g_strdup(error ? error->message : "invalid XDG Print portal response");
        break;
    }
    return -1;
}

static int print_pdf(GDBusConnection *bus, int fd, const char *job, const char *paper,
                     const char *orientation, uint32_t copies, RunePortalPageSize size,
                     guint *status, char **diagnostic) {
    g_autofree char *prepare = rune_portal_token("prepare_print");
    g_autofree char *count = g_strdup_printf("%u", copies);
    GVariantBuilder settings, page, options;
    g_variant_builder_init(&settings, G_VARIANT_TYPE_VARDICT);
    add_string(&settings, "orientation", orientation);
    add_string(&settings, "n-copies", count);
    g_variant_builder_init(&page, G_VARIANT_TYPE_VARDICT);
    add_string(&page, "PPDName", paper);
    add_string(&page, "Orientation", orientation);
    add_mm(&page, "Width", size.width_mm);
    add_mm(&page, "Height", size.height_mm);
    add_mm(&page, "MarginTop", size.margin_top_mm);
    add_mm(&page, "MarginBottom", size.margin_bottom_mm);
    add_mm(&page, "MarginLeft", size.margin_left_mm);
    add_mm(&page, "MarginRight", size.margin_right_mm);
    init_options(&options, prepare);

    g_autoptr(GVariant) prepared = NULL;
    int result = request(bus, "PreparePrint", prepare,
        g_variant_new("(ssa{sv}a{sv}a{sv})", "", job, &settings, &page, &options), NULL,
        status, &prepared, diagnostic);
    if (result != 1 || *status != 0) return result;

    g_autoptr(GError) error = NULL;
    g_autoptr(GUnixFDList) files = g_unix_fd_list_new();
    int index = g_unix_fd_list_append(files, fd, &error);
    if (index < 0) {
        *diagnostic = g_strdup(error ? error->message : "cannot duplicate print PDF");
        return -1;
    }
    g_autofree char *token = rune_portal_token("print");
    init_options(&options, token);
    guint ticket;
    if (g_variant_lookup(prepared, "token", "u", &ticket))
        g_variant_builder_add(&options, "{sv}", "token", g_variant_new_uint32(ticket));
    g_autoptr(GVariant) response = NULL;
    return request(bus, "Print", token,
        g_variant_new("(ssha{sv})", "", job, index, &options), files,
        status, &response, diagnostic);
}

int rune_linux_print_pdf(const char *app_id, int fd, const char *job, const char *paper,
                         const char *orientation, uint32_t copies, RunePortalPageSize size,
                         uint32_t *status, char **diagnostic) {
    g_autoptr(GMainContext) context = g_main_context_new();
    g_main_context_push_thread_default(context);
    g_autoptr(GDBusConnection) bus = rune_portal_open_session(context, PRINT_RPC_MS, NULL);
    int result = 0;
    char *reason = NULL;
    guint code = G_MAXUINT;
    if (bus) {
        g_dbus_connection_set_exit_on_close(bus, FALSE);
        rune_portal_register(bus, app_id, PRINT_RPC_MS, NULL);
        result = print_pdf(bus, fd, job, paper, orientation, copies, size, &code, &reason);
        g_dbus_connection_close_sync(bus, NULL, NULL);
    }
    g_main_context_pop_thread_default(context);
    if (status) *status = code;
    if (diagnostic) *diagnostic = reason;
    else g_free(reason);
    return result;
}

void rune_print_free(char *diagnostic) { g_free(diagnostic); }
#endif

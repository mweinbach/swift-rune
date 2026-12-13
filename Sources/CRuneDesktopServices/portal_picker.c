#if defined(__linux__) && !defined(__ANDROID__)
#include "services_internal.h"
#include "portal_request.h"
#include <stdarg.h>

#define RPC_TIMEOUT_MS 30000
#define FILE_CHOOSER "org.freedesktop.portal.FileChooser"

RunePortalPicker *rune_portal_picker_create(const char *parent, const char *app_id) {
    RunePortalPicker *job = g_new0(RunePortalPicker, 1);
    job->parent = g_strdup(parent ? parent : "");
    job->app_id = g_strdup(app_id);
    job->cancel = g_cancellable_new();
    return job;
}
void rune_portal_picker_cancel(RunePortalPicker *job) {
    if (job) g_cancellable_cancel(job->cancel);
}
void rune_portal_picker_free(RunePortalPicker *job) {
    if (!job) return;
    g_object_unref(job->cancel);
    g_free(job->parent);
    g_free(job->app_id);
    g_free(job->error);
    g_free(job);
}
const char *rune_portal_picker_error(const RunePortalPicker *job) {
    return job ? job->error : NULL;
}
static int fail(RunePortalPicker *job, const char *format, ...) G_GNUC_PRINTF(2, 3);
static int fail(RunePortalPicker *job, const char *format, ...) {
    va_list args;
    va_start(args, format);
    g_free(job->error);
    job->error = g_strdup_vprintf(format, args);
    va_end(args);
    return -1;
}

int rune_picker_filter_items(RuneDesktopPicker *picker, const char *name, const uint8_t *items, size_t length) {
    if (!picker || !name || !g_utf8_validate(name, -1, NULL) ||
        !items || !length || length > RUNE_CLIPBOARD_LIMIT) return 0;
    for (size_t offset = 0; offset < length;) {
        if (items[offset] != 1 && items[offset] != 2) return 0;
        ++offset;
        const uint8_t *end = memchr(items + offset, 0, length - offset);
        if (!end || end == items + offset ||
            !g_utf8_validate((const char *)items + offset, end - (items + offset), NULL)) return 0;
        offset = (size_t)(end - items) + 1;
    }
    return rune_mime_add(picker->filters, name, items, length);
}

/* GTK's filter adapter and the direct portal route share a lossless list
   of (pattern kind, UTF-8 bytes). The portal tags globs as 0 and MIME as 1. */
static GVariant *portal_filters(const RuneDesktopPicker *picker) {
    GVariantBuilder filters;
    g_variant_builder_init(&filters, G_VARIANT_TYPE("a(sa(us))"));
    for (size_t i = 0; i < picker->filters->count; ++i) {
        const struct RuneMimeEntry *filter = picker->filters->entries + i;
        GVariantBuilder items;
        g_variant_builder_init(&items, G_VARIANT_TYPE("a(us)"));
        if (filter->length && !filter->bytes[filter->length - 1]) {
            for (size_t offset = 0; offset < filter->length;) {
                guint kind = filter->bytes[offset++] == 2;
                const char *value = (const char *)filter->bytes + offset;
                g_variant_builder_add(&items, "(us)", kind, value);
                offset += strlen(value) + 1;
            }
        } else {
            g_auto(GStrv) list = g_strsplit((const char *)filter->bytes, ";", -1);
            for (char **item = list; *item; ++item) g_variant_builder_add(&items, "(us)", 0u, *item);
        }
        g_variant_builder_add(&filters, "(sa(us))", filter->type, &items);
    }
    return g_variant_ref_sink(g_variant_builder_end(&filters));
}

static char *local_path(const char *uri) {
    if (!g_str_has_prefix(uri, "file://")) return NULL;
    const char *authority = uri + 7;
    const char *path = strchr(authority, '/');
    if (!path || (path != authority &&
        (path - authority != 9 || g_ascii_strncasecmp(authority, "localhost", 9)))) return NULL;
    size_t size = strcspn(path, "?#");
    char *output = g_malloc(size + 1);
    size_t n = 0;
    for (size_t i = 0; i < size; ++i) {
        if (path[i] == '%' && i + 2 < size) {
            int hi = g_ascii_xdigit_value(path[i + 1]), lo = g_ascii_xdigit_value(path[i + 2]);
            if (hi >= 0 && lo >= 0) {
                /* A C URL bridge cannot preserve embedded NUL. Fail closed
                   instead of silently selecting a different path prefix. */
                if (!(hi || lo)) { g_free(output); return NULL; }
                output[n++] = (char)(hi * 16 + lo);
                i += 2;
                continue;
            }
        }
        output[n++] = path[i];
    }
    output[n] = 0;
    return output;
}

static int answer(RunePortalPicker *job, RuneDesktopPicker *picker, guint status, GVariant *values,
                  int save, int multiple, GVariant *filters) {
    if (status == 1 || status == 2) return 0;
    if (status) return fail(job, "file dialog portal response %u", status);
    g_autoptr(GVariant) uris = g_variant_lookup_value(values, "uris", G_VARIANT_TYPE_STRING_ARRAY);
    if (!uris || !g_variant_n_children(uris)) return 0;
    const gsize count = multiple ? g_variant_n_children(uris) : 1;
    if (count > 65536) return fail(job, "too many files selected");
    for (gsize i = 0; i < count; ++i) {
        const char *uri;
        g_variant_get_child(uris, i, "&s", &uri);
        g_autofree char *path = local_path(uri);
        if (!path) return fail(job, "file dialog returned a non-local URI: %s", uri);
        if (!rune_picker_add_path(picker, path)) return fail(job, "could not save the selected file path");
    }
    if (save && filters) {
        g_autoptr(GVariant) selected = g_variant_lookup_value(values, "current_filter", G_VARIANT_TYPE("(sa(us))"));
        for (gsize i = 0; selected && i < g_variant_n_children(filters); ++i) {
            g_autoptr(GVariant) filter = g_variant_get_child_value(filters, i);
            if (g_variant_equal(selected, filter)) { picker->selected_filter = i + 1; break; }
        }
    }
    return 1;
}

static int run(RunePortalPicker *job, GDBusConnection *bus, RuneDesktopPicker *picker,
               int save, int folders, int multiple, const char *title, const char *directory, const char *filename) {
    rune_portal_register(bus, job->app_id, RPC_TIMEOUT_MS, job->cancel);
    if (g_cancellable_is_cancelled(job->cancel)) return 0;
    g_autofree char *token = rune_portal_token("file_dialog");
    g_autoptr(GVariant) filters = !folders && picker->filters->count ? portal_filters(picker) : NULL;
    GVariantBuilder options;
    g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&options, "{sv}", "handle_token", g_variant_new_string(token));
    g_variant_builder_add(&options, "{sv}", "modal", g_variant_new_boolean(TRUE));
    if (picker->confirm_label)
        g_variant_builder_add(&options, "{sv}", "accept_label", g_variant_new_string(picker->confirm_label));
    if (filters) g_variant_builder_add(&options, "{sv}", "filters", filters);
    if (*directory)
        g_variant_builder_add(&options, "{sv}", "current_folder", g_variant_new_bytestring(directory));
    if (folders) g_variant_builder_add(&options, "{sv}", "directory", g_variant_new_boolean(TRUE));
    if (multiple) g_variant_builder_add(&options, "{sv}", "multiple", g_variant_new_boolean(TRUE));
    if (save && *filename)
        g_variant_builder_add(&options, "{sv}", "current_name", g_variant_new_string(filename));
    guint status = G_MAXUINT;
    g_autoptr(GVariant) values = NULL;
    g_autoptr(GError) error = NULL;
    RunePortalResult result = rune_portal_request(bus, RUNE_PORTAL_NAME, FILE_CHOOSER,
        save ? "SaveFile" : "OpenFile", token, g_variant_new("(ssa{sv})", job->parent, title, &options),
        NULL, RPC_TIMEOUT_MS, 0, job->cancel, &status, &values, &error);
    if (g_cancellable_is_cancelled(job->cancel)) return 0;
    switch (result) {
    case RUNE_PORTAL_CANCELLED: return 0;
    case RUNE_PORTAL_UNAVAILABLE: return -2;
    case RUNE_PORTAL_TIMED_OUT: return fail(job, "file dialog portal timed out");
    case RUNE_PORTAL_DISCONNECTED: return fail(job, "file dialog portal disconnected");
    case RUNE_PORTAL_RESPONSE: return answer(job, picker, status, values, save, multiple, filters);
    default: return fail(job, "%s", error ? error->message : "invalid file dialog portal reply");
    }
}
int rune_portal_picker_show(RunePortalPicker *job, RuneDesktopPicker *picker, int save, int folders, int multiple,
                            const char *title, const char *directory, const char *filename) {
    if (!job || !picker || !title || !directory || !filename) return -1;
    if (g_cancellable_is_cancelled(job->cancel)) return 0;
    g_autoptr(GMainContext) context = g_main_context_new();
    g_main_context_push_thread_default(context);
    g_autofree char *address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, job->cancel, NULL);
    g_autoptr(GDBusConnection) bus = address ? g_dbus_connection_new_for_address_sync(address,
        G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION,
        NULL, job->cancel, NULL) : NULL;
    int result = -2;
    if (bus) {
        g_dbus_connection_set_exit_on_close(bus, FALSE);
        result = run(job, bus, picker, save, folders, multiple && !save && !folders, title, directory, filename);
        g_dbus_connection_close_sync(bus, NULL, NULL);
    }
    g_main_context_pop_thread_default(context);
    return g_cancellable_is_cancelled(job->cancel) ? 0 : result;
}
#endif

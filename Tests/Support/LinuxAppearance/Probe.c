// Exercise the Swift host's real GIO observer on a private Settings portal.
// The service holds ReadAll until after the first live update.
#include "CRuneLinux.h"
#include <gio/gio.h>
#include <math.h>
#include <string.h>

#define BUS "org.freedesktop.portal.Desktop"
#define PATH "/org/freedesktop/portal/desktop"
#define SETTINGS "org.freedesktop.portal.Settings"
#define APPEARANCE "org.freedesktop.appearance"
#define DESKTOP "org.gnome.desktop.interface"
#define MOUSE "org.gnome.desktop.peripherals.mouse"
#define WM "org.gnome.desktop.wm.preferences"

static GDBusMethodInvocation *pending;
static RuneLinuxAppearance *observer;
static RuneLinuxPreferences values;

static void read_all(GDBusConnection *bus, const gchar *sender, const gchar *path,
                     const gchar *interface, const gchar *method, GVariant *args,
                     GDBusMethodInvocation *invocation, gpointer data) {
    (void)bus; (void)sender; (void)path; (void)interface; (void)data;
    g_assert_cmpstr(method, ==, "ReadAll");
    g_assert_null(pending);
    const gchar **names = NULL;
    g_variant_get(args, "(^a&s)", &names);
    g_assert_true(g_strv_contains(names, APPEARANCE));
    g_assert_true(g_strv_contains(names, DESKTOP));
    g_assert_true(g_strv_contains(names, MOUSE));
    g_assert_true(g_strv_contains(names, WM));
    g_free(names);
    pending = g_object_ref(invocation);
}

static void wait_until(gboolean (*ready)(void)) {
    gint64 end = g_get_monotonic_time() + 5 * G_TIME_SPAN_SECOND;
    while (!ready()) {
        g_assert_cmpint(g_get_monotonic_time(), <, end);
        if (!g_main_context_iteration(NULL, FALSE)) g_usleep(1000);
    }
}

static gboolean request_arrived(void) { return pending != NULL; }
static gboolean changed(void) { return rune_linux_appearance_take(observer, &values); }
static gboolean known_scale(void) { return changed() && values.textScale == 1.625; }
static gboolean known_clock(void) {
    return changed() && values.hourCycle == 12
        && (rune_linux_appearance_sources(observer) & RUNE_SETTING_CLOCK);
}
static gboolean known_color(void) { return changed() && values.hasAccent; }
static gboolean known_layout(void) { return changed() && values.layoutSource == 3; }
static gboolean reset(void) { return changed() && values.layoutSource < 2; }

static void send(GDBusConnection *bus, const char *group, const char *key, GVariant *value) {
    g_assert_true(g_dbus_connection_emit_signal(bus, NULL, PATH, SETTINGS, "SettingChanged",
                  g_variant_new("(ssv)", group, key, value), NULL));
}

static void answer(void) {
    GVariantBuilder groups;
    g_variant_builder_init(&groups, G_VARIANT_TYPE("a{sa{sv}}"));
    g_variant_builder_add_parsed(&groups, "{'org.freedesktop.appearance',"
        "{'accent-color': <(0.25, 0.5, 0.75)>, 'contrast': <uint32 1>,"
        " 'reduced-motion': <uint32 0>, 'reduced-transparency': <uint32 1>,"
        " 'color-scheme': <uint32 0>}}");
    g_variant_builder_add_parsed(&groups, "{'org.gnome.desktop.interface',"
        "{'text-scaling-factor': <1.2>, 'cursor-blink': <false>, 'cursor-blink-time': <int32 420>,"
        " 'enable-animations': <false>, 'clock-format': <'24h'>, 'overlay-scrolling': <false>}}");
    g_variant_builder_add_parsed(&groups, "{'org.gnome.desktop.peripherals.mouse',"
        "{'double-click': <uint32 265>}}");
    g_variant_builder_add_parsed(&groups, "{'org.gnome.desktop.wm.preferences',"
        "{'button-layout': <'menu:close'>}}");
    g_dbus_method_invocation_return_value(pending, g_variant_new("(a{sa{sv}})", &groups));
    g_clear_object(&pending);
}

static guint32 request_name(GDBusConnection *bus, gboolean acquire) {
    GVariant *res = g_dbus_connection_call_sync(bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
        "org.freedesktop.DBus", acquire ? "RequestName" : "ReleaseName",
        acquire ? g_variant_new("(su)", BUS, 4u) : g_variant_new("(s)", BUS),
        G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, 2000, NULL, NULL);
    g_assert_nonnull(res);
    guint32 result;
    g_variant_get(res, "(u)", &result);
    g_variant_unref(res);
    return result;
}

int main(void) {
    GDBusNodeInfo *node = g_dbus_node_info_new_for_xml(
        "<node><interface name='" SETTINGS "'><method name='ReadAll'>"
        "<arg type='as' direction='in'/><arg type='a{sa{sv}}' direction='out'/>"
        "</method><signal name='SettingChanged'><arg type='s'/><arg type='s'/><arg type='v'/>"
        "</signal></interface></node>", NULL);
    g_assert_nonnull(node);
    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    g_assert_nonnull(bus);
    GDBusInterfaceVTable methods = {.method_call = read_all};
    guint id = g_dbus_connection_register_object(bus, PATH, node->interfaces[0], &methods, NULL, NULL, NULL);
    g_assert_cmpuint(id, !=, 0);
    g_assert_cmpuint(request_name(bus, TRUE), ==, 1);

    observer = rune_linux_appearance_open();
    g_assert_false(rune_linux_appearance_ready(observer));
    g_assert_true(changed());
    g_assert_false(changed());
    wait_until(request_arrived);
    send(bus, DESKTOP, "text-scaling-factor", g_variant_new_variant(g_variant_new_double(1.625)));
    wait_until(known_scale);
    g_assert_cmpuint(rune_linux_appearance_sources(observer) & RUNE_SETTING_CLOCK, ==, 0);
    send(bus, DESKTOP, "clock-format", g_variant_new_string(" 12H "));
    wait_until(known_clock);
    g_assert_false(rune_linux_appearance_ready(observer));
    answer();
    wait_until(known_color);
    g_assert_true(rune_linux_appearance_ready(observer));
    g_assert_cmpfloat(values.textScale, ==, 1.625);
    g_assert_cmpfloat(values.red, ==, 0.25);
    g_assert_cmpfloat(values.green, ==, 0.5);
    g_assert_cmpfloat(values.blue, ==, 0.75);
    g_assert_cmpint(values.dark, ==, 0);
    g_assert_cmpint(values.reducedMotion, ==, 1);
    g_assert_cmpint(values.increasedContrast, ==, 1);
    g_assert_cmpint(values.reducedTransparency, ==, 1);
    g_assert_cmpint(values.cursorBlink, ==, 0);
    g_assert_cmpint(values.cursorBlinkTime, ==, 420);
    // A newer signal takes precedence over the delayed ReadAll answer.
    g_assert_cmpint(values.hourCycle, ==, 12);
    g_assert_cmpint(values.overlayScrolling, ==, 0);
    g_assert_cmpint(values.doubleClickTime, ==, 265);
    g_assert_cmpuint(rune_linux_appearance_sources(observer), ==,
                     RUNE_SETTING_SCHEME | RUNE_SETTING_MOTION | RUNE_SETTING_TRANSPARENCY |
                     RUNE_SETTING_DOUBLE_CLICK | RUNE_SETTING_BLINK_TIME | RUNE_SETTING_CLOCK);
    g_assert_cmpstr(values.buttonLayout, ==, "menu:close");
    g_assert_cmpint(values.layoutSource, ==, 2);
    send(bus, DESKTOP, "text-scaling-factor", g_variant_new_double(NAN));
    send(bus, MOUSE, "double-click", g_variant_new_int32(-7));
    send(bus, APPEARANCE, "accent-color", g_variant_new("(ddd)", 1.0, 3.0, 0.2));
    send(bus, DESKTOP, "enable-animations", g_variant_new_boolean(TRUE));
    send(bus, DESKTOP, "cursor-blink-time", g_variant_new_uint32(0));
    send(bus, DESKTOP, "clock-format", g_variant_new_string("24h"));
    send(bus, DESKTOP, "clock-format", g_variant_new_string("unknown"));
    send(bus, DESKTOP, "clock-format", g_variant_new_boolean(TRUE));
    send(bus, APPEARANCE, "button-placement",
         g_variant_new_parsed("([' close ', 'close', 'maximize'], ['close', 'minimize'])"));
    wait_until(known_layout);
    g_assert_cmpfloat(values.textScale, ==, 1.625);
    g_assert_cmpint(values.doubleClickTime, ==, 265);
    g_assert_cmpint(values.reducedMotion, ==, 0);
    g_assert_cmpfloat(values.red, ==, 0.25);
    g_assert_cmpint(values.cursorBlinkTime, ==, 0);
    g_assert_cmpint(values.hourCycle, ==, 24);
    g_assert_cmpstr(values.buttonLayout, ==, "close,maximize:minimize");

    g_assert_cmpuint(request_name(bus, FALSE), ==, 1);
    wait_until(reset);
    g_assert_true(rune_linux_appearance_ready(observer));
    g_assert_false(values.hasAccent);
    g_assert_cmpuint(rune_linux_appearance_sources(observer), ==, 0);
    rune_linux_appearance_refresh(observer);
    g_assert_true(changed());
    g_assert_cmpuint(request_name(bus, TRUE), ==, 1);
    wait_until(request_arrived);
    rune_linux_appearance_close(observer);
    answer();
    // A reply to the abandoned ReadAll must not touch freed observer memory.
    observer = rune_linux_appearance_open();
    wait_until(request_arrived);
    answer();
    wait_until(known_color);
    g_assert_cmpfloat(values.textScale, ==, 1.2);
    g_assert_cmpint(values.hourCycle, ==, 24);
    rune_linux_appearance_close(observer);
    g_dbus_connection_unregister_object(bus, id);
    g_dbus_node_info_unref(node);
    g_object_unref(bus);
    g_print("Settings portal launch, live, fallback and replacement checks passed\n");
    return 0;
}

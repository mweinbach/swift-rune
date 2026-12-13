// Real X11 windows and two independent peers on a private session bus.
#include "LinuxMenuInternal.h"
#include <X11/Xlib.h>
#include <assert.h>
#include <stdatomic.h>
#include <string.h>

#define SERVICE "_KDE_NET_WM_APPMENU_SERVICE_NAME"
#define PATH "_KDE_NET_WM_APPMENU_OBJECT_PATH"
#define WAIT(condition) do { \
    gint64 deadline = g_get_monotonic_time() + 5000000; \
    while (!(condition)) { \
        assert(g_get_monotonic_time() < deadline); \
        g_main_context_iteration(NULL, FALSE); \
        g_usleep(500); \
    } \
} while (0)

struct RuneLinuxWindow { Display *display; Window id; };
static atomic_int wakes;
static int registrations, removals, properties, layouts;
static uint32_t changed_revision;
static GDBusConnection *client;

uint32_t rune_linux_id(RuneLinuxWindow *host) { return (uint32_t)host->id; }
uint32_t rune_linux_wake_type(RuneLinuxWindow *host) { (void)host; return 1; }
void rune_linux_wake(uint32_t id, uint32_t type) { assert(id && type); ++wakes; }
int rune_linux_native_handles(RuneLinuxWindow *host, RuneLinuxNativeHandles *out) {
    *out = (RuneLinuxNativeHandles){.display = host->display, .xid = host->id};
    return 1;
}

static char *read_address(RuneLinuxWindow *w, const char *name) {
    int format;
    Atom actual;
    unsigned long length, after;
    unsigned char *data = NULL;
    Display *d = w->display;
    Atom atom = XInternAtom(d, name, False);
    assert(XGetWindowProperty(d, w->id, atom, 0, 256, False, AnyPropertyType, &actual, &format,
                              &length, &after, &data) == Success);
    if (!actual) { XFree(data); return NULL; }
    assert(actual == XInternAtom(d, "UTF8_STRING", False) && format == 8 && !after);
    assert(strlen((char *)data) == length);
    char *copy = g_strdup((char *)data);
    XFree(data);
    return copy;
}

static RuneLinuxMenuTree *tree(int revision, bool changed, bool nested) {
    RuneLinuxMenuTree *menu = rune_linux_menu_tree(nested ? 3 : 2, revision);
    rune_linux_menu_add(menu, 1, 0, "_File", true, true, -1, NULL);
    rune_linux_menu_add(menu, 2, 1, "Show__Tabs", true, false, changed, changed ? NULL : "Control\tShift\tt");
    rune_linux_menu_add(menu, 3, 1, NULL, false, false, -1, NULL);
    rune_linux_menu_add(menu, 4, 1, "Disabled", false, false, -1, NULL);
    if (nested) {
        rune_linux_menu_add(menu, 5, 1, "Export", true, true, -1, NULL);
        rune_linux_menu_add(menu, 6, 5, "_PDF", true, false, -1, "F6");
    }
    return menu;
}

static void registrar(GDBusConnection *bus, const char *sender, const char *path, const char *interface,
                      const char *method, GVariant *args, GDBusMethodInvocation *call, void *data) {
    (void)bus; (void)sender; (void)interface; (void)data;
    assert(!strcmp(path, RUNE_APP_REGISTRAR_PATH));
    uint32_t xid;
    g_variant_get_child(args, 0, "u", &xid);
    assert(xid);
    if (!strcmp(method, "RegisterWindow")) {
        const char *object;
        g_variant_get_child(args, 1, "&o", &object);
        assert(g_str_has_prefix(object, "/MenuBar/"));
        ++registrations;
    } else {
        g_assert_cmpstr(method, ==, "UnregisterWindow");
        ++removals;
    }
    g_dbus_method_invocation_return_value(call, NULL);
}

static void claim(bool own) {
    GVariant *args = own ? g_variant_new("(su)", RUNE_APP_REGISTRAR, 4) : g_variant_new("(s)", RUNE_APP_REGISTRAR);
    g_autoptr(GVariant) result = g_dbus_connection_call_sync(client, "org.freedesktop.DBus", "/org/freedesktop/DBus",
        "org.freedesktop.DBus", own ? "RequestName" : "ReleaseName", args, NULL, 0, 2000, NULL, NULL);
    uint32_t code;
    assert(result);
    g_variant_get(result, "(u)", &code);
    assert(code == 1);
}

static void signal_received(GDBusConnection *bus, const char *sender, const char *path, const char *interface,
                            const char *signal, GVariant *body, void *data) {
    (void)bus; (void)sender; (void)path; (void)interface; (void)data;
    if (!strcmp(signal, "LayoutUpdated")) {
        int32_t parent;
        g_variant_get(body, "(ui)", &changed_revision, &parent);
        assert(!parent);
        ++layouts;
    } else {
        g_assert_cmpstr(signal, ==, "ItemsPropertiesUpdated");
        g_autofree char *printed = g_variant_print(body, FALSE);
        g_assert_cmpstr(printed, ==, "([(2, {'toggle-state': <1>})], [(2, ['shortcut'])])");
        ++properties;
    }
}

static GVariant *request(const char *service, const char *path, const char *method, GVariant *args) {
    g_autoptr(GError) error = NULL;
    GVariant *reply = g_dbus_connection_call_sync(client, service, path, RUNE_DBUSMENU, method,
        args, NULL, G_DBUS_CALL_FLAGS_NONE, 3000, NULL, &error);
    g_assert_no_error(error);
    return reply;
}

static void check_tree(const char *service, const char *path) {
    const char *filter[] = {"label", "nonexistent", NULL};
    g_autoptr(GVariant) layout = request(service, path, "GetLayout", g_variant_new("(ii^as)", 0, 1, filter));
    g_autofree char *summary = g_variant_print(layout, FALSE);
    g_assert_cmpstr(summary, ==, "(2, (0, {}, [<(1, {'label': <'_File'>}, @av [])>]))");
    g_autoptr(GVariant) full = request(service, path, "GetLayout", g_variant_new("(iias)", 0, -1, NULL));
    g_autofree char *text = g_variant_print(full, FALSE);
    assert(strstr(text, "'children-display': <'submenu'>"));
    assert(strstr(text, "'shortcut': <[['Control', 'Shift', 't']]>"));
    assert(strstr(text, "'toggle-type': <'checkmark'>"));
    assert(strstr(text, "'type': <'separator'>"));
    assert(strstr(text, "'enabled': <false>"));
    g_autoptr(GVariant) rows = request(service, path, "GetGroupProperties", g_variant_new("(ai^as)", NULL, filter));
    g_autofree char *printed = g_variant_print(rows, FALSE);
    g_assert_cmpstr(printed, ==, "([(1, {'label': <'_File'>}), (2, {'label': <'Show__Tabs'>}), (3, {}), (4, {'label': <'Disabled'>})],)");
    g_autoptr(GVariant) title = request(service, path, "GetProperty", g_variant_new("(is)", 2, "label"));
    g_autofree char *label = g_variant_print(title, FALSE);
    g_assert_cmpstr(label, ==, "(<'Show__Tabs'>,)");
    g_autoptr(GError) error = NULL;
    assert(!g_dbus_connection_call_sync(client, service, path, RUNE_DBUSMENU, "GetProperty",
        g_variant_new("(is)", 4, "toggle-state"), NULL, 0, 2000, NULL, &error));
    g_assert_error(error, G_DBUS_ERROR, G_DBUS_ERROR_INVALID_ARGS);
    g_autoptr(GVariant) show = request(service, path, "AboutToShow", g_variant_new("(i)", 1));
    gboolean populate;
    g_variant_get(show, "(b)", &populate);
    assert(!populate);
    g_autoptr(GVariant) groups = request(service, path, "AboutToShowGroup",
        g_variant_new_parsed("([int32 0, 1, 4, -1, 42],)"));
    g_autofree char *unknown = g_variant_print(groups, FALSE);
    g_assert_cmpstr(unknown, ==, "([], [-1, 42])");
}

static void check_events(RuneLinuxMenu *menu, const char *service, const char *path) {
    GVariantBuilder events;
    g_variant_builder_init(&events, G_VARIANT_TYPE("a(isvu)"));
    for (int i = 0; i <= 5; ++i)
        g_variant_builder_add(&events, "(isvu)", i, "clicked", g_variant_new_boolean(FALSE), 0u);
    g_variant_builder_add(&events, "(isvu)", 2, "hovered", g_variant_new_boolean(FALSE), 0u);
    g_autoptr(GVariant) result = request(service, path, "EventGroup", g_variant_new("(a(isvu))", &events));
    g_autofree char *unknown = g_variant_print(result, FALSE);
    g_assert_cmpstr(unknown, ==, "([5],)");
    RuneLinuxMenuAction action;
    assert(rune_linux_menu_next(menu, &action) && action.id == 2 && action.revision == 11);
    assert(!rune_linux_menu_next(menu, &action));
}

int main(void) {
    Display *display = XOpenDisplay(NULL);
    assert(display);
    client = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    assert(client);
    static const GDBusInterfaceVTable vtable = {.method_call = registrar};
    g_autoptr(GDBusNodeInfo) info = g_dbus_node_info_new_for_xml(
        "<node><interface name='" RUNE_APP_REGISTRAR "'>"
        "<method name='RegisterWindow'><arg type='u'/><arg type='o'/></method>"
        "<method name='UnregisterWindow'><arg type='u'/></method></interface></node>", NULL);
    guint reg = g_dbus_connection_register_object(client, RUNE_APP_REGISTRAR_PATH, info->interfaces[0],
                                                  &vtable, NULL, NULL, NULL);
    assert(reg);
    RuneLinuxWindow a = {display, XCreateSimpleWindow(display, DefaultRootWindow(display), 0, 0, 10, 10, 0, 0, 0)};
    RuneLinuxWindow b = {display, XCreateSimpleWindow(display, DefaultRootWindow(display), 0, 0, 10, 10, 0, 0, 0)};
    XSync(display, False);
    RuneLinuxMenu *first = rune_linux_menu_open(&a, tree(11, false, false));
    RuneLinuxMenu *second = rune_linux_menu_open(&b, tree(13, false, false));
    assert(first && second);
    WAIT(rune_linux_menu_poll(first).window_announced && rune_linux_menu_poll(second).window_announced);
    assert(!rune_linux_menu_poll(first).registrar_owned && wakes);
    g_autofree char *service = read_address(&a, SERVICE);
    g_autofree char *path = read_address(&a, PATH);
    g_autofree char *other_service = read_address(&b, SERVICE);
    g_autofree char *other_path = read_address(&b, PATH);
    assert(!strcmp(service, other_service) && strcmp(path, other_path));
    assert(g_str_has_prefix(service, ":") && g_str_has_prefix(path, "/MenuBar/"));
    claim(true);
    WAIT(registrations == 2 && rune_linux_menu_poll(first).registrar_owned);
    claim(false);
    WAIT(!rune_linux_menu_poll(first).registrar_owned && !rune_linux_menu_poll(second).registrar_owned);
    claim(true);
    WAIT(registrations == 4 && rune_linux_menu_poll(second).registrar_owned);
    check_tree(service, path);
    check_events(first, service, path);

    guint signals = g_dbus_connection_signal_subscribe(client, service, RUNE_DBUSMENU, NULL,
        path, NULL, 0, signal_received, NULL, NULL);
    // Same layout and properties, different action revision. Only the latter changes.
    rune_linux_menu_update(first, tree(21, false, false));
    rune_linux_menu_update(first, tree(22, true, false));
    WAIT(properties == 1);
    rune_linux_menu_update(first, tree(23, true, true));
    WAIT(layouts == 1);
    assert(properties == 1 && changed_revision == 3);
    g_autoptr(GVariant) click = request(service, path, "Event",
        g_variant_new("(isvu)", 6, "clicked", g_variant_new_int32(0), 0u));
    RuneLinuxMenuAction action;
    assert(click && rune_linux_menu_next(first, &action) && action.id == 6 && action.revision == 23);
    assert(!rune_linux_menu_next(second, &action));
    g_dbus_connection_signal_unsubscribe(client, signals);
    rune_linux_menu_close(first);
    assert(!read_address(&a, PATH) && !read_address(&a, SERVICE));
    WAIT(removals == 1);
    check_tree(other_service, other_path);
    rune_linux_menu_close(second);
    WAIT(removals == 2);
    assert(!read_address(&b, PATH) && !read_address(&b, SERVICE));

    // Last release can race with a still-pending session connection.
    for (int i = 0; i < 10; ++i) rune_linux_menu_close(rune_linux_menu_open(&a, tree(11, false, false)));
    RuneLinuxMenu *final = rune_linux_menu_open(&a, tree(11, false, false));
    WAIT(rune_linux_menu_poll(final).window_announced);
    rune_linux_menu_shutdown();
    WAIT(rune_linux_menu_poll(final).disconnected);
    assert(!read_address(&a, PATH) && !read_address(&a, SERVICE));
    rune_linux_menu_close(final);
    g_dbus_connection_unregister_object(client, reg);
    g_object_unref(client);
    XCloseDisplay(display);
    g_print("Linux AppMenu session, X11 properties, actions and updates passed\n");
    return 0;
}

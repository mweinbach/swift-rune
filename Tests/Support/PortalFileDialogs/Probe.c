#include "portal_request.h"
#include <assert.h>
#include <string.h>

void test_portal_format(void) {
    g_autofree char *first = rune_portal_token("shortcuts_create");
    g_autofree char *second = rune_portal_token("shortcuts_create");
    g_autofree char *third = rune_portal_token("file_dialog");
    assert(strcmp(first, second) && strcmp(second, third));
    assert(g_str_has_prefix(first, "rune_shortcuts_create_") && g_str_has_prefix(third, "rune_file_dialog_"));
    g_autofree char *p = rune_portal_request_path(":1.42", "rune_shortcuts_1");
    g_autofree char *q = rune_portal_request_path("1.99", "tok_2");
    assert(!strcmp(p, RUNE_PORTAL_PATH "/request/1_42/rune_shortcuts_1"));
    assert(!strcmp(q, RUNE_PORTAL_PATH "/request/1_99/tok_2"));
    assert(!rune_portal_request_path("", "tok"));
    assert(!rune_portal_request_path(":", "tok"));
    assert(!rune_portal_request_path(":1.42", ""));
    assert(!rune_portal_request_path(":1.42", "bad-token"));
    assert(!rune_portal_request_path(":1.42", "bad/token"));
    assert(!rune_portal_request_path(":1./42", "ok"));
    const char *absent[] = {
        "ServiceUnknown", "NameHasNoOwner", "UnknownInterface", "UnknownMethod", "UnknownObject",
        "Spawn.ExecFailed", "Spawn.ForkFailed", "Spawn.ChildExited", "Spawn.ChildSignaled",
        "Spawn.Failed", "Spawn.ServiceNotFound", "Spawn.FileInvalid", "Spawn.PermissionsInvalid", NULL
    };
    for (size_t i = 0; absent[i]; ++i) {
        g_autofree char *full = g_strconcat("org.freedesktop.DBus.Error.", absent[i], NULL);
        assert(rune_portal_unavailable_name(full));
    }
    const char *failed[] = { "", "Failed", "AccessDenied", "InteractiveAuthorizationRequired",
        "InvalidArgs", "NoReply", "TimedOut", "Disconnected", NULL };
    for (size_t i = 0; failed[i]; ++i) {
        g_autofree char *full = g_strconcat("org.freedesktop.DBus.Error.", failed[i], NULL);
        assert(!rune_portal_unavailable_name(full));
    }
}

int test_portal_deadline(void) {
    g_autoptr(GDBusConnection) bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!bus) return 0;
    g_autofree char *token = rune_portal_token("test_deadline");
    GVariantBuilder options;
    g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&options, "{sv}", "handle_token", g_variant_new_string(token));
    return rune_portal_request(bus, RUNE_PORTAL_NAME, "org.freedesktop.portal.FileChooser",
        "OpenFile", token, g_variant_new("(ssa{sv})", "", "deadline", &options), NULL,
        2000, 50, NULL, NULL, NULL, NULL) == RUNE_PORTAL_TIMED_OUT;
}

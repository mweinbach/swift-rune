#include "RuneDesktopOpenUrlActivation.h"
#if defined(__linux__) && !defined(__ANDROID__)
#include <gio/gio.h>

int rune_desktop_open_url_with_token(const char *url, const char *token) {
    if (!url) return 0;
    /* A plain GAppLaunchContext carries only these environment edits to the child; Rune's own
       process environment is never mutated. */
    GAppLaunchContext *context = g_app_launch_context_new();
    if (token && *token) {
        g_app_launch_context_setenv(context, "XDG_ACTIVATION_TOKEN", token);
        g_app_launch_context_unsetenv(context, "DESKTOP_STARTUP_ID");
    } else {
        g_app_launch_context_unsetenv(context, "XDG_ACTIVATION_TOKEN");
    }
    int launched = g_app_info_launch_default_for_uri(url, context, NULL);
    g_object_unref(context);
    return launched;
}
#else
int rune_desktop_open_url_with_token(const char *url, const char *token) {
    (void)url; (void)token;
    return 0;
}
#endif

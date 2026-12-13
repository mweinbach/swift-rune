#ifndef RUNE_PORTAL_REQUEST_H
#define RUNE_PORTAL_REQUEST_H
#include <gio/gio.h>

#define RUNE_PORTAL_NAME "org.freedesktop.portal.Desktop"
#define RUNE_PORTAL_PATH "/org/freedesktop/portal/desktop"
#define RUNE_PORTAL_REQUEST "org.freedesktop.portal.Request"
#define RUNE_PORTAL_REGISTRY "org.freedesktop.host.portal.Registry"

typedef enum {
    RUNE_PORTAL_RESPONSE,
    RUNE_PORTAL_UNAVAILABLE,
    RUNE_PORTAL_CANCELLED,
    RUNE_PORTAL_TIMED_OUT,
    RUNE_PORTAL_DISCONNECTED,
    RUNE_PORTAL_ERROR
} RunePortalResult;

GDBusConnection *rune_portal_open_session(GMainContext *, guint rpc_ms, GError **error);
char *rune_portal_token(const char *prefix);
char *rune_portal_request_path(const char *sender, const char *token);
int rune_portal_unavailable_name(const char *error_name);
void rune_portal_register(GDBusConnection *, const char *app_id, int rpc_ms, GCancellable *cancel);

/* The bus belongs to the caller. Observe signals on a private GLib context so
   a consent prompt cannot dispatch another window or hotkey registration.
   response_ms=0 keeps the reply channel open until cancelled or disconnected. */
RunePortalResult rune_portal_request(GDBusConnection *, const char *destination, const char *interface,
    const char *method, const char *token, GVariant *parameters, GUnixFDList *files,
    int rpc_ms, unsigned response_ms, GCancellable *cancel,
    guint *status, GVariant **values, GError **error);
#endif

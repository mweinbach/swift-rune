#if defined(__linux__) && !defined(__ANDROID__)
#include "CRuneLinux.h"
#include <stdlib.h>
#include <string.h>
#include <xcb/xcb.h>

// Keep the event-loop connection and SDL_Window out of background queries.
// The server reports BadWindow after destruction, so a stale XID is unknown.
int rune_linux_query_minimized(uint32_t xid) {
    if (!xid) return -1;
    xcb_connection_t *c = xcb_connect(NULL, NULL);
    if (!c) return -1;
    int result = -1;
    if (xcb_connection_has_error(c)) goto out;
    const char *names[] = { "WM_STATE", "_NET_WM_STATE", "_NET_WM_STATE_HIDDEN" };
    xcb_intern_atom_cookie_t requests[3];
    for (int i = 0; i < 3; ++i)
        requests[i] = xcb_intern_atom(c, 0, (uint16_t)strlen(names[i]), names[i]);
    xcb_atom_t atoms[3];
    for (int i = 0; i < 3; ++i) {
        xcb_intern_atom_reply_t *reply = xcb_intern_atom_reply(c, requests[i], NULL);
        if (!reply) goto out;
        atoms[i] = reply->atom;
        free(reply);
    }
    xcb_get_property_cookie_t icccm = xcb_get_property(c, 0, xid, atoms[0], atoms[0], 0, 2);
    xcb_get_property_cookie_t ewmh = xcb_get_property(c, 0, xid, atoms[1], XCB_ATOM_ATOM, 0, 256);
    xcb_get_property_reply_t *wm = xcb_get_property_reply(c, icccm, NULL);
    xcb_get_property_reply_t *net = xcb_get_property_reply(c, ewmh, NULL);
    if (wm && net) {
        // IconicState (ICCCM) or _NET_WM_STATE_HIDDEN. Bare X servers
        // without a window manager report neither property.
        result = wm->format == 32 && wm->type == atoms[0] && wm->value_len >= 1 &&
                 ((uint32_t *)xcb_get_property_value(wm))[0] == 3;
        if (net->format == 32 && net->type == XCB_ATOM_ATOM) {
            xcb_atom_t *states = xcb_get_property_value(net);
            for (uint32_t i = 0; i < net->value_len; ++i)
                if (states[i] == atoms[2]) { result = 1; break; }
        }
    }
    free(net);
    free(wm);
out:
    xcb_disconnect(c);
    return result;
}
#endif

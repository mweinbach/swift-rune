#if defined(__linux__) && !defined(__ANDROID__)
// PlaceRequest can be created on a background producer thread before SDL
// starts, or after it stops. Use a dedicated XCB connection and never touch
// the SDL display or consume events queued on the application's connection.
#include "CRuneLinux.h"
#include <stdlib.h>
#include <xcb/xcb.h>

int rune_linux_sample_placement_pointer(int32_t *x, int32_t *y) {
    const char *display = getenv("DISPLAY");
    if (!x || !y || !display || !*display) return 0;
    int screen = 0;
    xcb_connection_t *connection = xcb_connect(display, &screen);
    if (!connection) return 0;
    int ok = 0;
    if (!xcb_connection_has_error(connection)) {
        xcb_screen_iterator_t current = xcb_setup_roots_iterator(xcb_get_setup(connection));
        while (current.rem && screen-- > 0) xcb_screen_next(&current);
        if (current.rem) {
            xcb_query_pointer_cookie_t cookie = xcb_query_pointer(connection, current.data->root);
            xcb_query_pointer_reply_t *reply = xcb_query_pointer_reply(connection, cookie, NULL);
            if (reply && reply->same_screen) {
                *x = reply->root_x;
                *y = reply->root_y;
                ok = 1;
            }
            free(reply);
        }
    }
    xcb_disconnect(connection);
    return ok;
}
#endif

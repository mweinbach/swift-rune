#if defined(__linux__) && !defined(__ANDROID__)
#include "CRuneLinux.h"
#include <SDL2/SDL_syswm.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef SDL_VIDEO_DRIVER_X11
#include <X11/Xlib-xcb.h>
#include <xcb/xcb.h>
#endif

uint8_t *rune_linux_xft_property(RuneLinuxWindow *host, bool settings, size_t *size) {
    if (!host || !size) return NULL;
    *size = 0;
#ifdef SDL_VIDEO_DRIVER_X11
    SDL_Window *window = SDL_GetWindowFromID(rune_linux_id(host));
    SDL_SysWMinfo wm;
    SDL_VERSION(&wm.version);
    if (!window || !SDL_GetWindowWMInfo(window, &wm) || wm.subsystem != SDL_SYSWM_X11) return NULL;
    Display *display = wm.info.x11.display;
    xcb_connection_t *connection = XGetXCBConnection(display);
    XWindowAttributes attrs;
    if (!connection || !XGetWindowAttributes(display, wm.info.x11.window, &attrs)) return NULL;
    xcb_window_t owner = attrs.root;
    xcb_atom_t property = XCB_ATOM_RESOURCE_MANAGER;
    if (settings) {
        char selection[48];
        snprintf(selection, sizeof(selection), "_XSETTINGS_S%d", XScreenNumberOfScreen(attrs.screen));
        Atom atom = XInternAtom(display, selection, True);
        property = XInternAtom(display, "_XSETTINGS_SETTINGS", True);
        if (!atom || !property) return NULL;
        owner = XGetSelectionOwner(display, atom);
        if (!owner) return NULL;
    }
    // The settings owner may disappear between requests. XCB allows a
    // synchronous miss without reporting a BadWindow through SDL's Xlib handler.
    xcb_get_property_cookie_t request = xcb_get_property(connection, false, owner, property,
        settings ? XCB_GET_PROPERTY_TYPE_ANY : XCB_ATOM_STRING, 0, 1u << 16);
    xcb_get_property_reply_t *reply = xcb_get_property_reply(connection, request, NULL);
    if (!reply) return NULL;
    int length = xcb_get_property_value_length(reply);
    uint8_t *bytes = NULL;
    if (reply->format == 8 && length > 0 && length <= (1 << 18)) {
        bytes = malloc((size_t)length);
        if (bytes) {
            memcpy(bytes, xcb_get_property_value(reply), (size_t)length);
            *size = (size_t)length;
            // XSETTINGS uses the Xlib byte-order constants on some desktops.
            if (settings && bytes[0] == LSBFirst) bytes[0] = 'l';
            if (settings && bytes[0] == MSBFirst) bytes[0] = 'B';
        }
    }
    free(reply);
    return bytes;
#else
    return NULL;
#endif
}
#endif

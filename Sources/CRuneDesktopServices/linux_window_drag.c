#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneDesktopServices.h"
#include "wayland_drag.h"
#include <SDL.h>
#include <SDL_syswm.h>

#ifdef SDL_VIDEO_DRIVER_X11
#include <X11/Xlib.h>
#include <X11/Xatom.h>

// The atom may still exist after a change of WM. Check the current screen's
// advertisement both when arming the secondary press and when posting it.
static Atom x11_window_menu_atom(const SDL_SysWMinfo *info, Window *root) {
    Display *display = info->info.x11.display;
    Atom menu = XInternAtom(display, "_GTK_SHOW_WINDOW_MENU", True);
    if (menu == None) return None;
    Atom supported = XInternAtom(display, "_NET_SUPPORTED", True);
    XWindowAttributes attrs;
    if (supported == None || !XGetWindowAttributes(display, info->info.x11.window, &attrs)) return None;
    *root = attrs.root;
    int format;
    Atom type, result = None;
    unsigned long count, remaining;
    unsigned char *data = NULL;
    if (XGetWindowProperty(display, *root, supported, 0, 4096, False, XA_ATOM,
                           &type, &format, &count, &remaining, &data) == Success &&
        type == XA_ATOM && format == 32 && data) {
        Atom *atoms = (Atom *)data;
        for (unsigned long i = 0; i < count; ++i) {
            if (atoms[i] == menu) { result = menu; break; }
        }
    }
    if (data) XFree(data);
    return result;
}

static int request_x11_window_menu(const SDL_SysWMinfo *info, int x, int y) {
    Display *display = info->info.x11.display;
    Window window = info->info.x11.window, root, child;
    Atom menu = x11_window_menu_atom(info, &root);
    int rx, ry;
    if (menu == None || !XTranslateCoordinates(display, window, root,
            CLAMP(x, -32768, 32767), CLAMP(y, -32768, 32767), &rx, &ry, &child)) return 0;
    XEvent event = {0};
    event.xclient.type = ClientMessage;
    event.xclient.window = window;
    event.xclient.message_type = menu;
    event.xclient.format = 32;
    event.xclient.data.l[0] = 2; // XI2 virtual core pointer, as sent by GTK.
    event.xclient.data.l[1] = rx;
    event.xclient.data.l[2] = ry;
    int sent = XSendEvent(display, root, False, SubstructureRedirectMask | SubstructureNotifyMask, &event);
    XFlush(display);
    return sent != 0;
}

static int request_x11_move_resize(const SDL_SysWMinfo *info, int direction) {
    Display *display = info->info.x11.display;
    Window window = info->info.x11.window, root = None, child = None;
    int x, y, wx, wy;
    unsigned int mask;
    if (!XQueryPointer(display, window, &root, &child, &x, &y, &wx, &wy, &mask)) return 0;
    if (!(mask & (Button1Mask | Button2Mask | Button3Mask))) return 0;
    Atom atom = XInternAtom(display, "_NET_WM_MOVERESIZE", True);
    if (atom == None) return 0;
    XEvent event = {0};
    event.xclient.type = ClientMessage;
    event.xclient.window = window;
    event.xclient.message_type = atom;
    event.xclient.format = 32;
    event.xclient.data.l[0] = x;
    event.xclient.data.l[1] = y;
    event.xclient.data.l[2] = direction;
    event.xclient.data.l[3] = mask & Button1Mask ? 1 : mask & Button2Mask ? 2 : 3;
    event.xclient.data.l[4] = 1; /* normal application */
    SDL_CaptureMouse(SDL_FALSE);
    XUngrabPointer(display, CurrentTime);
    int sent = XSendEvent(display, root, False, SubstructureRedirectMask | SubstructureNotifyMask, &event);
    if (sent) {
        // The WM now owns the grab and receives the physical button release.
        // Finish SDL2's local press too, or it will discard the next press as
        // a duplicate. Keep the release on our own Xlib queue.
        XEvent release = {0};
        release.xbutton = (XButtonEvent) {
            .type = ButtonRelease, .display = display, .window = window, .root = root,
            .time = CurrentTime, .x = wx, .y = wy, .x_root = x, .y_root = y,
            .state = mask, .button = (unsigned int)event.xclient.data.l[3], .same_screen = True
        };
        XPutBackEvent(display, &release);
    }
    XFlush(display);
    return sent != 0;
}
#endif

/* EWMH directions 0 through 7 resize clockwise from north-west, 8 moves. */
int rune_desktop_linux_drag_window(uint32_t id, int direction) {
    if (direction < 0 || direction > 8) return 0;
    SDL_Window *window = SDL_GetWindowFromID(id);
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (!window || !SDL_GetWindowWMInfo(window, &info)) return 0;
    if (direction != 8 && !(SDL_GetWindowFlags(window) & SDL_WINDOW_RESIZABLE)) return 0;
#ifdef SDL_VIDEO_DRIVER_X11
    if (info.subsystem == SDL_SYSWM_X11) return request_x11_move_resize(&info, direction);
#endif
#if defined(SDL_VIDEO_DRIVER_WAYLAND) && SDL_VERSION_ATLEAST(2, 0, 18)
    if (info.subsystem == SDL_SYSWM_WAYLAND && info.info.wl.xdg_toplevel) {
        struct RuneWaylandDragContext context;
        if (!rune_wayland_drag_context(id, &context) || !context.seat || !context.serial) return 0;
        // Stable xdg-shell v1. Borrow SDL's role and the initiating input serial.
        struct wl_proxy *top = (struct wl_proxy *)info.info.wl.xdg_toplevel;
        if (direction == 8) {
            wl_proxy_marshal(top, 5 /* xdg_toplevel.move */, context.seat, context.serial);
        } else {
            static const uint32_t edges[] = {5, 1, 9, 8, 10, 2, 6, 4};
            wl_proxy_marshal(top, 6 /* xdg_toplevel.resize */, context.seat, context.serial, edges[direction]);
        }
        wl_display_flush(context.display);
        return 1;
    }
#endif
    return 0;
}

int rune_desktop_linux_window_menu_trigger(uint32_t id) {
    SDL_Window *window = SDL_GetWindowFromID(id);
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (!window || !SDL_GetWindowWMInfo(window, &info)) return 0;
#ifdef SDL_VIDEO_DRIVER_X11
    if (info.subsystem == SDL_SYSWM_X11) {
        Window root;
        return x11_window_menu_atom(&info, &root) != None ? 2 : 0;
    }
#endif
#if defined(SDL_VIDEO_DRIVER_WAYLAND) && SDL_VERSION_ATLEAST(2, 0, 18)
    if (info.subsystem == SDL_SYSWM_WAYLAND && info.info.wl.xdg_toplevel) return 1;
#endif
    return 0;
}

int rune_desktop_linux_window_menu(uint32_t id, int keyboard, int x, int y) {
    SDL_Window *window = SDL_GetWindowFromID(id);
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (!window || !SDL_GetWindowWMInfo(window, &info)) return 0;
    if (keyboard) x = y = 0;
#ifdef SDL_VIDEO_DRIVER_X11
    if (info.subsystem == SDL_SYSWM_X11) return request_x11_window_menu(&info, x, y);
#endif
#if defined(SDL_VIDEO_DRIVER_WAYLAND) && SDL_VERSION_ATLEAST(2, 0, 18)
    if (info.subsystem == SDL_SYSWM_WAYLAND && info.info.wl.xdg_toplevel) {
        struct RuneWaylandDragContext context;
        if (!rune_wayland_drag_context(id, &context) || !context.seat) return 0;
        uint32_t serial = keyboard ? context.keyboard_serial : context.serial;
        if (!serial) return 0;
        struct wl_proxy *top = (struct wl_proxy *)info.info.wl.xdg_toplevel;
        wl_proxy_marshal(top, 4 /* xdg_toplevel.show_window_menu */, context.seat,
                         serial, MAX(x, 0), MAX(y, 0));
        wl_display_flush(context.display);
        return 1;
    }
#endif
    return 0;
}
#endif

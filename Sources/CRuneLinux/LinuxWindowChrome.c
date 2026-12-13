#if defined(__linux__) && !defined(__ANDROID__)
#include "CRuneLinux.h"
#include "../CSDL2/shim.h"
#include <SDL2/SDL_syswm.h>
#include <stdlib.h>
#include <string.h>

void rune_linux_origin(RuneLinuxWindow *host, int *x, int *y) {
    SDL_GetWindowPosition(SDL_GetWindowFromID(rune_linux_id(host)), x, y);
}

void rune_linux_toggle_maximized(RuneLinuxWindow *host) {
    SDL_Window *window = SDL_GetWindowFromID(rune_linux_id(host));
    if (SDL_GetWindowFlags(window) & SDL_WINDOW_MAXIMIZED) SDL_RestoreWindow(window);
    else SDL_MaximizeWindow(window);
}
int32_t rune_linux_window_mode(RuneLinuxWindow *host) {
    SDL_Window *window = SDL_GetWindowFromID(rune_linux_id(host));
    if (!window) return 0;
    Uint32 flags = SDL_GetWindowFlags(window);
    return (flags & SDL_WINDOW_FULLSCREEN ? 1 : 0) | (flags & SDL_WINDOW_MAXIMIZED ? 2 : 0);
}

void rune_linux_toggle_fullscreen(RuneLinuxWindow *host) {
    SDL_Window *window = SDL_GetWindowFromID(rune_linux_id(host));
    SDL_SetWindowFullscreen(window, SDL_GetWindowFlags(window) & SDL_WINDOW_FULLSCREEN ? 0 : SDL_WINDOW_FULLSCREEN_DESKTOP);
}

bool rune_linux_has_mouse(RuneLinuxWindow *host) {
    return SDL_GetMouseFocus() == SDL_GetWindowFromID(rune_linux_id(host));
}

void *rune_linux_set_cursor(int kind) {
    if (kind == RuneLinuxCursorHidden) {
        SDL_ShowCursor(SDL_DISABLE);
        return NULL;
    }
    SDL_ShowCursor(SDL_ENABLE);
    SDL_SystemCursor shape;
    switch (kind) {
    case RuneLinuxCursorHand: shape = SDL_SYSTEM_CURSOR_HAND; break;
    case RuneLinuxCursorText: shape = SDL_SYSTEM_CURSOR_IBEAM; break;
    case RuneLinuxCursorNo: shape = SDL_SYSTEM_CURSOR_NO; break;
    case RuneLinuxCursorMove: shape = SDL_SYSTEM_CURSOR_SIZEALL; break;
    case RuneLinuxCursorColumn: shape = SDL_SYSTEM_CURSOR_SIZEWE; break;
    case RuneLinuxCursorRow: shape = SDL_SYSTEM_CURSOR_SIZENS; break;
    case RuneLinuxCursorCross: shape = SDL_SYSTEM_CURSOR_CROSSHAIR; break;
    case RuneLinuxCursorNWSE: shape = SDL_SYSTEM_CURSOR_SIZENWSE; break;
    case RuneLinuxCursorNESW: shape = SDL_SYSTEM_CURSOR_SIZENESW; break;
    case RuneLinuxCursorProgress: shape = SDL_SYSTEM_CURSOR_WAITARROW; break;
    case RuneLinuxCursorWait: shape = SDL_SYSTEM_CURSOR_WAIT; break;
    default:
        SDL_SetCursor(SDL_GetDefaultCursor());
        return NULL;
    }
    SDL_Cursor *cursor = SDL_CreateSystemCursor(shape);
    SDL_SetCursor(cursor ? cursor : SDL_GetDefaultCursor());
    return cursor;
}

void *rune_linux_set_image_cursor(const uint8_t *rgba, int w, int h, int sizeW, int sizeH, int hx, int hy) {
    SDL_ShowCursor(SDL_ENABLE);
    if (!rgba || w < 1 || w > 1024 || h < 1 || h > 1024 ||
        sizeW < 1 || sizeW > 1024 || sizeH < 1 || sizeH > 1024 ||
        hx < 0 || hx >= sizeW || hy < 0 || hy >= sizeH) {
        SDL_SetCursor(SDL_GetDefaultCursor());
        return NULL;
    }
    SDL_Surface *source = SDL_CreateRGBSurfaceWithFormatFrom((void *)rgba, w, h, 32, w * 4, SDL_PIXELFORMAT_RGBA32);
    SDL_Surface *scaled = SDL_CreateRGBSurfaceWithFormat(0, sizeW, sizeH, 32, SDL_PIXELFORMAT_RGBA32);
    SDL_Cursor *cursor = NULL;
    if (source && scaled) {
        SDL_SetSurfaceBlendMode(source, SDL_BLENDMODE_NONE);
        if (SDL_BlitScaled(source, NULL, scaled, NULL) == 0)
            cursor = SDL_CreateColorCursor(scaled, hx, hy);
    }
    if (scaled) SDL_FreeSurface(scaled);
    if (source) SDL_FreeSurface(source);
    SDL_SetCursor(cursor ? cursor : SDL_GetDefaultCursor());
    return cursor;
}

void rune_linux_free_cursor(void *cursor) {
    if (cursor) SDL_FreeCursor(cursor);
}

#ifdef SDL_VIDEO_DRIVER_WAYLAND
#include <wayland-client.h>
static void global(void *data, struct wl_registry *registry, uint32_t id, const char *name, uint32_t version) {
    (void)registry; (void)id;
    if (version && !strcmp(name, "zxdg_decoration_manager_v1")) *(int *)data = 1;
}
static void removed(void *data, struct wl_registry *registry, uint32_t id) {
    (void)data; (void)registry; (void)id;
}
static const struct wl_registry_listener listener = {global, removed};
#endif

int32_t rune_linux_decoration_manager(void) {
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    // Probe before SDL creates the first native frame. Do not touch SDL's
    // event queue or consume an embedding application's inherited socket.
    if (!rune_linux_is_wayland() || getenv("WAYLAND_SOCKET")) return -1;
    struct wl_display *display = wl_display_connect(NULL);
    if (!display) return -1;
    struct wl_registry *registry = wl_display_get_registry(display);
    int has_manager = 0;
    if (!registry || wl_registry_add_listener(registry, &listener, &has_manager) ||
        wl_display_roundtrip(display) < 0) has_manager = -1;
    if (registry) wl_registry_destroy(registry);
    wl_display_disconnect(display);
    return has_manager;
#else
    return -1;
#endif
}

#ifdef SDL_VIDEO_DRIVER_X11
#include <X11/Xlib-xcb.h>
#include <xcb/xcb.h>

static xcb_get_property_cookie_t property(xcb_connection_t *connection, xcb_window_t window,
                                          xcb_atom_t key, xcb_atom_t type, uint32_t limit) {
    if (!key) return (xcb_get_property_cookie_t){0};
    return xcb_get_property(connection, 0, window, key, type, 0, limit);
}

static RuneLinuxWmValues words(xcb_connection_t *connection, xcb_get_property_cookie_t cookie,
                             xcb_atom_t type, bool exact) {
    if (!cookie.sequence) return (RuneLinuxWmValues){0};
    xcb_get_property_reply_t *reply = xcb_get_property_reply(connection, cookie, NULL);
    if (!reply || reply->type != type || reply->format != 32 || (exact && reply->bytes_after)) {
        free(reply);
        return (RuneLinuxWmValues){0};
    }
    return (RuneLinuxWmValues){xcb_get_property_value(reply), reply->value_len, reply};
}

static void x11_snapshot(SDL_Window *window, Display *display, Window xid, RuneLinuxChrome *out) {
    xcb_connection_t *conn = XGetXCBConnection(display);
    if (!conn || xcb_connection_has_error(conn)) return;
    const char *names[] = {
        "_NET_SUPPORTED", "_NET_FRAME_EXTENTS", "_GTK_EDGE_CONSTRAINTS", "_NET_WM_ALLOWED_ACTIONS",
        "_NET_WM_STATE", "_NET_WORKAREA", "_NET_CURRENT_DESKTOP", "_GTK_SHOW_WINDOW_MENU",
        "_NET_WM_ACTION_MINIMIZE", "_NET_WM_ACTION_MAXIMIZE_HORZ", "_NET_WM_ACTION_MAXIMIZE_VERT",
        "_NET_WM_ACTION_FULLSCREEN", "_NET_WM_ACTION_CLOSE", "_NET_WM_STATE_MAXIMIZED_HORZ",
        "_NET_WM_STATE_MAXIMIZED_VERT", "_NET_WM_STATE_FULLSCREEN"
    };
    // Pipeline atom lookup, geometry and ancestry on SDL's display without
    // changing the connection's event ownership or selecting other clients.
    xcb_intern_atom_cookie_t requests[SDL_arraysize(names)];
    xcb_atom_t atoms[SDL_arraysize(names)];
    for (size_t i = 0; i < SDL_arraysize(names); ++i)
        requests[i] = xcb_intern_atom(conn, 1, (uint16_t)strlen(names[i]), names[i]);
    xcb_query_tree_cookie_t qtree = xcb_query_tree(conn, xid);
    xcb_get_geometry_cookie_t qgeometry = xcb_get_geometry(conn, xid);
    for (size_t i = 0; i < SDL_arraysize(names); ++i) {
        xcb_intern_atom_reply_t *reply = xcb_intern_atom_reply(conn, requests[i], NULL);
        atoms[i] = reply ? reply->atom : XCB_ATOM_NONE;
        free(reply);
    }
    xcb_query_tree_reply_t *tree = xcb_query_tree_reply(conn, qtree, NULL);
    xcb_get_geometry_reply_t *geometry = xcb_get_geometry_reply(conn, qgeometry, NULL);
    if (!tree || !geometry) { free(tree); free(geometry); return; }
    xcb_window_t root = tree->root, frame = tree->parent;
    out->framed = frame && frame != root;
    out->edges_atom = atoms[2];
    out->menu_atom = atoms[7];
    out->minimize_atom = atoms[8];
    out->max_h_atom = atoms[9];
    out->max_v_atom = atoms[10];
    out->fullscreen_atom = atoms[11];
    out->close_atom = atoms[12];
    out->max_h_state = atoms[13];
    out->max_v_state = atoms[14];
    out->fullscreen_state = atoms[15];
    xcb_get_property_cookie_t supported = property(conn, root, atoms[0], XCB_ATOM_ATOM, 4096);
    xcb_get_property_cookie_t extents = property(conn, xid, atoms[1], XCB_ATOM_CARDINAL, 8);
    xcb_get_property_cookie_t client_edges = property(conn, xid, atoms[2], XCB_ATOM_CARDINAL, 4);
    xcb_get_property_cookie_t frame_edges = property(conn, frame, out->framed ? atoms[2] : 0, XCB_ATOM_CARDINAL, 4);
    xcb_get_property_cookie_t allowed = property(conn, xid, atoms[3], XCB_ATOM_ATOM, 256);
    xcb_get_property_cookie_t state = property(conn, xid, atoms[4], XCB_ATOM_ATOM, 64);
    xcb_get_property_cookie_t area = property(conn, root, atoms[5], XCB_ATOM_CARDINAL, 256);
    xcb_get_property_cookie_t desktop = property(conn, root, atoms[6], XCB_ATOM_CARDINAL, 4);
    xcb_translate_coordinates_cookie_t qpos = xcb_translate_coordinates(conn, xid, root, 0, 0);
    out->supported = words(conn, supported, XCB_ATOM_ATOM, false);
    out->extents = words(conn, extents, XCB_ATOM_CARDINAL, true);
    out->client_edges = words(conn, client_edges, XCB_ATOM_CARDINAL, true);
    out->frame_edges = words(conn, frame_edges, XCB_ATOM_CARDINAL, true);
    out->allowed = words(conn, allowed, XCB_ATOM_ATOM, false);
    out->state = words(conn, state, XCB_ATOM_ATOM, false);
    out->workareas = words(conn, area, XCB_ATOM_CARDINAL, false);
    out->desktop = words(conn, desktop, XCB_ATOM_CARDINAL, true);
    xcb_translate_coordinates_reply_t *position = xcb_translate_coordinates_reply(conn, qpos, NULL);
    if (position && position->same_screen) {
        out->x = position->dst_x;
        out->y = position->dst_y;
        out->width = geometry->width;
        out->height = geometry->height;
        out->x11 = true;
    }
    free(position);
    free(tree);
    free(geometry);
    SDL_Rect monitor;
    int index = SDL_GetWindowDisplayIndex(window);
    if (index >= 0 && !SDL_GetDisplayBounds(index, &monitor) && monitor.w > 0 && monitor.h > 0) {
        out->monitor_x = monitor.x;
        out->monitor_y = monitor.y;
        out->monitor_width = (uint32_t)monitor.w;
        out->monitor_height = (uint32_t)monitor.h;
    }
}
#endif

uint32_t rune_linux_toplevel_version(RuneLinuxWindow *host) {
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    SDL_Window *window = host ? SDL_GetWindowFromID(rune_linux_id(host)) : NULL;
    SDL_SysWMinfo info = {0};
    SDL_VERSION(&info.version);
    if (window && (SDL_GetWindowFlags(window) & SDL_WINDOW_SHOWN) &&
        SDL_GetWindowWMInfo(window, &info) && info.subsystem == SDL_SYSWM_WAYLAND &&
        info.info.wl.xdg_toplevel)
        return wl_proxy_get_version((struct wl_proxy *)info.info.wl.xdg_toplevel);
#endif
    return 0;
}

void rune_linux_chrome_read(RuneLinuxWindow *host, RuneLinuxChrome *out) {
    if (!out) return;
    *out = (RuneLinuxChrome){0};
    SDL_Window *window = host ? SDL_GetWindowFromID(rune_linux_id(host)) : NULL;
    if (!window) return;
    Uint32 flags = SDL_GetWindowFlags(window);
    out->valid = true;
    out->maximized = (flags & SDL_WINDOW_MAXIMIZED) != 0;
    out->fullscreen = (flags & SDL_WINDOW_FULLSCREEN) != 0;
    out->resizable = (flags & SDL_WINDOW_RESIZABLE) != 0;
    out->decorated = (flags & SDL_WINDOW_BORDERLESS) == 0;
    SDL_SysWMinfo info = {0};
    SDL_VERSION(&info.version);
    if (!SDL_GetWindowWMInfo(window, &info)) return;
#ifdef SDL_VIDEO_DRIVER_X11
    if (info.subsystem == SDL_SYSWM_X11) x11_snapshot(window, info.info.x11.display, info.info.x11.window, out);
#endif
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    out->wayland = info.subsystem == SDL_SYSWM_WAYLAND;
    if (out->wayland && out->decorated) {
        int top = 0;
        out->client_border = !SDL_GetWindowBordersSize(window, &top, NULL, NULL, NULL) && top > 0;
    }
#endif
}

void rune_linux_chrome_release(RuneLinuxChrome *out) {
    if (!out) return;
    free(out->extents.reply);
    free(out->client_edges.reply);
    free(out->frame_edges.reply);
    free(out->state.reply);
    free(out->allowed.reply);
    free(out->supported.reply);
    free(out->workareas.reply);
    free(out->desktop.reply);
    *out = (RuneLinuxChrome){0};
}
#endif

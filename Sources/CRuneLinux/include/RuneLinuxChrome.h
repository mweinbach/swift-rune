#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif
struct RuneLinuxWindow;

// One if the server offers xdg-decoration, zero if it does not, -1 on probe error.
int32_t rune_linux_decoration_manager(void);

// Returns the negotiated xdg_toplevel protocol version, or 0 before mapping,
// after unmapping, and on backends that do not expose an xdg_toplevel.
uint32_t rune_linux_toplevel_version(struct RuneLinuxWindow *host);

// Window flags use SDL on both native backends. X11 properties also carry
// typed 32-bit replies, which remain valid until rune_linux_chrome_release.
typedef struct {
    const uint32_t *values;
    uint32_t count;
    void *reply;
} RuneLinuxWmValues;

typedef struct {
    bool valid, x11, wayland, framed, maximized, fullscreen, resizable, decorated, client_border;
    int32_t x, y, monitor_x, monitor_y;
    uint32_t width, height, monitor_width, monitor_height;
    uint32_t edges_atom, menu_atom, minimize_atom, max_h_atom, max_v_atom, fullscreen_atom, close_atom;
    uint32_t max_h_state, max_v_state, fullscreen_state;
    RuneLinuxWmValues extents, client_edges, frame_edges, state, allowed, supported, workareas, desktop;
} RuneLinuxChrome;

void rune_linux_chrome_read(struct RuneLinuxWindow *host, RuneLinuxChrome *result);
void rune_linux_chrome_release(RuneLinuxChrome *result);
#ifdef __cplusplus
}
#endif

// Real Wayland registry events and asynchronous callbacks on a private
// display. Replace only SDL's focus and text functions to count re-enables.
#define _POSIX_C_SOURCE 200809L
#include <assert.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>
#include <wayland-client.h>
#include <wayland-server-core.h>
#include <SDL2/SDL.h>
#include <SDL2/SDL_syswm.h>

#ifdef SDL_VIDEO_DRIVER_WAYLAND
static struct wl_display *server, *display;
static int starts, rects;
#if SDL_VERSION_ATLEAST(2, 0, 22)
static int clears;
#define SDL_ClearComposition() (++clears)
#endif
static Uint32 focus = 1;
static SDL_bool active = SDL_TRUE;
static SDL_Window *test_window(void) { return (SDL_Window *)&focus; }
static SDL_bool test_info(SDL_Window *window, SDL_SysWMinfo *info) {
    assert(window == test_window());
    info->subsystem = SDL_SYSWM_WAYLAND;
    info->info.wl.display = display;
    return SDL_TRUE;
}
static void test_rect(const SDL_Rect *r) {
    assert(r->x == -4 && r->y == 28 && r->w == 2 && r->h == 18);
    rects++;
}
#define SDL_GetWindowWMInfo test_info
#define SDL_GetKeyboardFocus test_window
#define SDL_GetWindowID(window) (focus)
#define SDL_SetTextInputRect test_rect
#define SDL_IsTextInputActive() (active)
#define SDL_StartTextInput() (++starts)
#include "../../../Sources/CRuneLinux/LinuxWaylandTextInput.c"

static void unexpected_bind(struct wl_client *client, void *data, uint32_t version, uint32_t id) {
    (void)client; (void)data; (void)version; (void)id;
    assert(0 && "only SDL may bind the seat and text manager");
}
static struct wl_global *announce(const struct wl_interface *type) {
    struct wl_global *global = wl_global_create(server, type, 1, NULL, unexpected_bind);
    assert(global);
    return global;
}

static void pump(void) {
    assert(wl_display_flush(display) >= 0);
    assert(wl_event_loop_dispatch(wl_display_get_event_loop(server), 0) >= 0);
    wl_display_flush_clients(server);
    struct pollfd fd = { .fd = wl_display_get_fd(display), .events = POLLIN };
    if (poll(&fd, 1, 0) > 0) assert(wl_display_dispatch(display) >= 0);
}

int main(void) {
    alarm(5);
    int pair[2];
    assert(!socketpair(AF_UNIX, SOCK_STREAM, 0, pair));
    server = wl_display_create();
    assert(server && wl_client_create(server, pair[0]));
    display = wl_display_connect_to_fd(pair[1]);
    assert(display);
    static const struct wl_interface text = { .name = "zwp_text_input_manager_v3", .version = 1 };
    struct wl_global *manager = announce(&text);
    struct wl_global *seat = announce(&wl_seat_interface);
    SDL_setenv("SDL_IM_MODULE", "", 1);
    rune_wayland_text_input_open(test_window());
    rune_wayland_text_input_open(test_window());
    pump();
    rune_linux_set_ime_rect(-4, 28, 2, 18);
#if SDL_VERSION_ATLEAST(2, 0, 22)
    assert(!rune_linux_clear_ime(0));
    assert(!rune_linux_clear_ime(2));
    assert(rune_linux_clear_ime(1));
    assert(clears == 1);
#endif
    announce(&wl_output_interface);
    pump();
    pump();
    assert(!starts && rects == 1);

    wl_global_destroy(seat);
    seat = announce(&wl_seat_interface);
    pump();
    assert(!starts); // Wait for SDL's registry listener too.
    pump();
    assert(starts == 1 && rects == 2);

    // Adjacent global changes coalesce. A new field owns its own caret.
    focus = 2;
#if SDL_VERSION_ATLEAST(2, 0, 22)
    assert(!rune_linux_clear_ime(1));
    assert(rune_linux_clear_ime(2));
    assert(clears == 2);
#endif
    wl_global_destroy(manager);
    wl_global_destroy(seat);
    announce(&text);
    seat = announce(&wl_seat_interface);
    pump();
    pump();
    assert(starts == 2 && rects == 2);

    // A disappearing seat, disabled input or teardown before the callback
    // must not leave a late enable for this window or a subsequent window.
    wl_global_destroy(seat);
    seat = announce(&wl_seat_interface);
    wl_global_destroy(seat);
    pump();
    pump();
    active = SDL_FALSE;
    seat = announce(&wl_seat_interface);
    pump();
    pump();
    assert(starts == 2 && rects == 2);
    active = SDL_TRUE;
    wl_global_destroy(seat);
    seat = announce(&wl_seat_interface);
    pump();
    rune_wayland_text_input_close();
    pump();
    SDL_setenv("SDL_IM_MODULE", "fcitx", 1);
    rune_wayland_text_input_open(test_window());
    pump();
    wl_global_destroy(seat);
    announce(&wl_seat_interface);
    pump();
    pump();
    rune_wayland_text_input_close();
    assert(starts == 2 && rects == 2);

    wl_display_disconnect(display);
    wl_display_destroy_clients(server);
    wl_display_destroy(server);
    return 0;
}
#else
int main(void) { return 0; }
#endif

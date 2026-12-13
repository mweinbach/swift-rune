#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneLinuxWayland.h"
#include "CRuneLinux.h"
#include "LinuxWaylandTextInput.h"

#ifdef SDL_VIDEO_DRIVER_WAYLAND
#include <SDL2/SDL_syswm.h>
#include <wayland-client.h>

// SDL2 binds zwp_text_input_v3 to the seat, independent of pointer,
// keyboard and touch capabilities. A new seat gets a fresh text input,
// but SDL2 only enables it on StartTextInput. Observe global replacement
// once per display without binding another seat or consuming its input.
static _Thread_local struct {
    struct wl_display *display;
    uint64_t display_generation;
    struct wl_registry *registry;
    struct wl_callback *sync;
    uint32_t seat, manager;
    bool ready;
    SDL_Rect caret;
    Uint32 owner;
} input;

static Uint32 focused_window(void) {
    SDL_Window *window = SDL_GetKeyboardFocus();
    return window ? SDL_GetWindowID(window) : 0;
}

static void synced(void *data, struct wl_callback *callback, uint32_t serial) {
    (void)data; (void)serial;
    wl_callback_destroy(callback);
    input.sync = NULL;
    if (!input.ready) {
        input.ready = true;
        return;
    }
    if (!input.manager || !input.seat || !SDL_IsTextInputActive()) return;
    SDL_StartTextInput();
    if (input.caret.w > 0 && input.caret.h > 0 && input.owner == focused_window())
        SDL_SetTextInputRect(&input.caret);
}

// A callback on SDL's default queue runs after SDL has processed the
// registry announcements. No blocking roundtrip or extra event pump.
static void after_registry(void) {
    if (input.sync || !rune_linux_wayland_display_matches(input.display, input.display_generation)) return;
    static const struct wl_callback_listener listener = { synced };
    input.sync = wl_display_sync(input.display);
    if (input.sync) wl_callback_add_listener(input.sync, &listener, NULL);
}

static void added(void *data, struct wl_registry *registry, uint32_t name,
                  const char *interface, uint32_t version) {
    (void)data; (void)registry; (void)version;
    if (!SDL_strcmp(interface, "wl_seat")) input.seat = name;
    else if (!SDL_strcmp(interface, "zwp_text_input_manager_v3")) input.manager = name;
    else return;
    if (input.ready && input.seat && input.manager) after_registry();
}

static void removed(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data; (void)registry;
    if (name == input.seat) input.seat = 0;
    if (name == input.manager) input.manager = 0;
}
#endif

void rune_wayland_text_input_open(SDL_Window *window) {
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    const char *module = SDL_getenv("SDL_IM_MODULE");
    if (input.registry || (module && !SDL_strcmp(module, "fcitx"))) return;
    SDL_SysWMinfo info = {0};
    SDL_VERSION(&info.version);
    if (!SDL_GetWindowWMInfo(window, &info) || info.subsystem != SDL_SYSWM_WAYLAND ||
        !info.info.wl.display) return;
    static const struct wl_registry_listener listener = { added, removed };
    input.display = info.info.wl.display;
    input.display_generation = rune_linux_wayland_bind_display(input.display);
    if (!input.display_generation) return;
    input.registry = wl_display_get_registry(input.display);
    if (!input.registry) return;
    wl_registry_add_listener(input.registry, &listener, NULL);
    after_registry();
#else
    (void)window;
#endif
}

void rune_wayland_text_input_close(void) {
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    if (rune_linux_wayland_display_matches(input.display, input.display_generation)) {
        if (input.sync) wl_callback_destroy(input.sync);
        if (input.registry) wl_registry_destroy(input.registry);
    }
    SDL_zero(input);
#endif
}

// SDL manages a single text-input seat. A losing window must not clear
// the new owner's composition when a deferred focus update arrives.
bool rune_linux_clear_ime(uint32_t owner) {
#if SDL_VERSION_ATLEAST(2, 0, 22)
    SDL_Window *focused = SDL_GetKeyboardFocus();
    if (owner && focused && SDL_GetWindowID(focused) == owner) {
        SDL_ClearComposition();
        return true;
    }
#else
    (void)owner;
#endif
    return false;
}

void rune_linux_set_ime_rect(int x, int y, int w, int h) {
    SDL_Rect rect = { x, y, w, h };
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    if (input.registry) {
        input.caret = rect;
        input.owner = focused_window();
    }
#endif
    SDL_SetTextInputRect(&rect);
}
#endif

#pragma once
#if defined(__linux__) && !defined(__ANDROID__)
#include "CRuneLinux.h"
#include <SDL2/SDL.h>
#include <SDL2/SDL_syswm.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>

#define POPUP_QUEUE_CAPACITY 256
// Only used on the SDL thread. Detach before any deferred popup teardown.
#define RUNE_WAYLAND_INPUT_GROUP "rune.wayland.input_group"
struct RuneLinuxPopupGroup {
    SDL_Window *window;
    uint32_t id, wake;
    bool wayland, disconnected;
    RuneLinuxPopup *first;
    RuneLinuxPopupInput latest;
    EGLDisplay display;
    EGLConfig config;
    struct PopupWaylandGroup *wl;
    struct PopupX11Group *x;
    struct PopupWatch *watch;
};

struct RuneLinuxPopup {
    RuneLinuxPopupGroup *group;
    RuneLinuxPopup *parent, *next;
    bool passive, grabbed, mapped, done, failed, configured, waiting;
    RuneLinuxPopupConfiguration configuration;
    RuneLinuxEvent queue[POPUP_QUEUE_CAPACITY];
    unsigned head, count;
    EGLContext context;
    EGLSurface surface;
    struct PopupWayland *wl;
    struct PopupX11 *x;
};

void popup_watch(RuneLinuxPopupGroup *group, int fd);
void popup_unwatch(RuneLinuxPopupGroup *group);
bool popup_info(RuneLinuxPopupGroup *group, SDL_SysWMinfo *info);
void popup_enqueue(RuneLinuxPopup *popup, RuneLinuxEvent event);
void popup_text(RuneLinuxPopup *popup, const char *text, unsigned modifiers, bool repeat);
void popup_key(RuneLinuxPopup *popup, uint32_t symbol, uint32_t hardware, unsigned modifiers,
               bool pressed, bool repeat);
bool popup_egl(RuneLinuxPopupGroup *group, EGLenum platform, void *connection);
bool popup_drawable(RuneLinuxPopup *popup, EGLNativeWindowType window);
void popup_release_drawable(RuneLinuxPopup *popup);

bool popup_x11_connect(RuneLinuxPopupGroup *group, const SDL_SysWMinfo *info);
void popup_x11_disconnect(RuneLinuxPopupGroup *group);
bool popup_x11_origin(RuneLinuxPopupGroup *group, RuneLinuxPopup *parent, int32_t *x, int32_t *y);
RuneLinuxPopupResult popup_x11_open(RuneLinuxPopup *popup, const RuneLinuxPopupPlacement *placement,
                                    bool grab);
RuneLinuxPopupResult popup_x11_move(RuneLinuxPopup *popup, const RuneLinuxPopupPlacement *placement,
                                    uint32_t token);
bool popup_x11_map(RuneLinuxPopup *popup);
void popup_x11_close(RuneLinuxPopup *popup);
void popup_x11_pump(RuneLinuxPopupGroup *group);
bool popup_x11_keyboard(const RuneLinuxPopupGroup *group);

bool popup_wl_connect(RuneLinuxPopupGroup *group, const SDL_SysWMinfo *info);
void popup_wl_disconnect(RuneLinuxPopupGroup *group);
RuneLinuxPopupResult popup_wl_open(RuneLinuxPopup *popup, const RuneLinuxPopupPlacement *placement,
                                   const RuneLinuxPopupInput *grab);
RuneLinuxPopupResult popup_wl_move(RuneLinuxPopup *popup, const RuneLinuxPopupPlacement *placement,
                                   uint32_t token);
bool popup_wl_frame(RuneLinuxPopup *popup);
void popup_wl_cancel_frame(RuneLinuxPopup *popup);
void popup_wl_abandon(RuneLinuxPopupGroup *group);
void popup_wl_close(RuneLinuxPopup *popup);
void popup_wl_pump(RuneLinuxPopupGroup *group);
bool popup_wl_keyboard(const RuneLinuxPopupGroup *group);
#endif

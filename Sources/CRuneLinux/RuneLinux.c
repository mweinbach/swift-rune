#ifdef __linux__
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif
#include "CRuneLinux.h"
#include "LinuxNotificationWindow.h"
#include "LinuxWindowGeometry.h"
#include "RuneNotifyLinuxFocus.h"
#include "../CSDL2/shim.h"
#include "LinuxWindowAlpha.h"
#include "LinuxCPUFrames.h"
#include "LinuxVideoSession.h"
#include "LinuxWaylandTextInput.h"
#include <pthread.h>
#include "X11ResizeSync.h"
#include <stdlib.h>
#include <limits.h>
#ifdef SDL_VIDEO_DRIVER_X11
#include <X11/Xutil.h>
#endif
#ifdef SDL_VIDEO_DRIVER_WAYLAND
#include "WaylandSync.h"
#endif

struct RuneLinuxWindow {
    SDL_Window *window;
    char *app_id;
    SDL_GLContext context;
    RuneAlphaDrawable alpha;
    RuneLinuxCPUFrames *cpu;
    RuneX11ResizeSync *resize_sync;
    uint32_t id, wake;
    bool right_alt_held, right_alt_is_altgr;
    unsigned keymap_generation;
    enum { float_done, float_fixed, float_owed } float_on_open;
    int aspect_numerator, aspect_denominator;
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    struct wl_callback *float_frame;
#endif
    bool click_through, opacity_zero;
    bool swap_paced;
    bool observes_wayland_input;
    uint32_t refresh_checked;
    int32_t refresh_hz;
    unsigned refresh_generation;
    RuneLinuxWindowOptions options;
};

static uint32_t group_wake_type;
enum { touch_code = 0x52544340, relative_code = 0x52574d52, app_wake_code = 0x52574150 };
struct RelativeMotion {
    Uint32 type, timestamp, window_id;
    Sint32 code;
    float x, y;
    int logical;
};
SDL_COMPILE_TIME_ASSERT(relative_event_size, sizeof(struct RelativeMotion) <= sizeof(SDL_Event));
SDL_COMPILE_TIME_ASSERT(relative_event_code, offsetof(struct RelativeMotion, code) == offsetof(SDL_UserEvent, code));
// SDL owns the entire event payload even if an embedding host flushes the queue.
struct NativeTouchEvent {
    Uint32 type, timestamp, window_id;
    Sint32 code;
    Uint32 seat;
    Sint32 finger;
    float x, y;
};
SDL_COMPILE_TIME_ASSERT(touch_event_size, sizeof(struct NativeTouchEvent) <= sizeof(SDL_Event));
SDL_COMPILE_TIME_ASSERT(touch_event_code, offsetof(struct NativeTouchEvent, code) == offsetof(SDL_UserEvent, code));
static unsigned keymap_generation;
static unsigned display_generation = 1;
static int (*resolve_altgr)(uint32_t window_id);
static int (*has_native_touch)(uint32_t window_id);
static unsigned wayland_windows;
static _Thread_local bool wayland_video_thread;
static _Thread_local bool collecting_input;
#include "LinuxWaylandWake.h"
int rune_linux_collecting_native_input(void) { return collecting_input; }
/* SDL2's queued event union has trailing storage beyond SDL_MouseWheelEvent.
   Keep its public fields intact while marking events produced by our native
   pump. An application-pushed wheel must never consume a compositor frame. */
static const Uint32 native_wheel_tag = 0x5257484c;
SDL_COMPILE_TIME_ASSERT(wheel_queue_marker, sizeof(SDL_MouseWheelEvent) + sizeof(Uint32) <= sizeof(SDL_Event));
static const Uint32 native_finger_tag = 0x52544647;
SDL_COMPILE_TIME_ASSERT(finger_queue_marker, sizeof(SDL_TouchFingerEvent) + sizeof(Uint32) <= sizeof(SDL_Event));

static bool sdl_tracks_finger(SDL_TouchID device, SDL_FingerID id) {
    for (int i = 0; i < SDL_GetNumTouchDevices(); ++i) {
        if (SDL_GetTouchDevice(i) != device) continue;
        for (int j = 0; j < SDL_GetNumTouchFingers(device); ++j) {
            const SDL_Finger *finger = SDL_GetTouchFinger(device, j);
            if (finger && finger->id == id) return true;
        }
        break;
    }
    return false;
}

static int SDLCALL mark_native_input(void *unused, SDL_Event *event) {
    (void)unused;
    if (event->type == SDL_MOUSEWHEEL) {
        Uint8 *slot = event->padding + sizeof(SDL_Event) - sizeof(native_wheel_tag);
        /* A caller can push a copy of a previously delivered wheel. */
        SDL_memset(slot, 0, sizeof(native_wheel_tag));
        if (collecting_input && event->wheel.which == 0 && event->wheel.direction == SDL_MOUSEWHEEL_NORMAL) {
            SDL_Window *sdl = SDL_GetWindowFromID(event->wheel.windowID);
            if (sdl && SDL_GetWindowData(sdl, "RuneLinuxWindow")) SDL_memcpy(slot, &native_wheel_tag, sizeof(native_wheel_tag));
        }
    } else if (event->type == SDL_FINGERDOWN || event->type == SDL_FINGERMOTION || event->type == SDL_FINGERUP) {
        Uint8 *slot = event->padding + sizeof(SDL_Event) - sizeof(native_finger_tag);
        SDL_memset(slot, 0, sizeof(native_finger_tag));
        // SDL inserts a hardware finger before posting DOWN and removes it after posting UP.
        // Application-pushed contacts do not populate the device's finger list.
        if (wayland_video_thread && sdl_tracks_finger(event->tfinger.touchId, event->tfinger.fingerId))
            SDL_memcpy(slot, &native_finger_tag, sizeof(native_finger_tag));
    }
    return 1;
}

void rune_linux_set_native_touch_resolver(int (*resolve)(uint32_t)) {
    has_native_touch = resolve;
}

void rune_linux_set_altgr_resolver(int (*resolve)(uint32_t window_id)) {
    resolve_altgr = resolve;
}

// A desktop process can close a group and then start a new one. Mesa
// indexes EGLDisplays by the native pointer. If the next wl_display has
// the same address, a leftover initialized display would send requests to
// dead objects (including the old wl_shm) on the new Wayland connection.
struct VideoEGLDisplay {
    EGLDisplay display;
    struct VideoEGLDisplay *next;
};

static unsigned video_clients;
static bool owns_video;
static pthread_mutex_t video_lock = PTHREAD_MUTEX_INITIALIZER;
static struct VideoEGLDisplay *video_displays;
#ifdef SDL_VIDEO_DRIVER_WAYLAND
// SDL retains this connection until the final video subsystem release.
// A group of sibling windows shares one teardown roundtrip.
static struct wl_display *teardown_display;
#endif

static bool begin_video(void) {
    bool fresh = SDL_WasInit(SDL_INIT_VIDEO) == 0;
    if (SDL_InitSubSystem(SDL_INIT_VIDEO) < 0) return false;
    if (!video_clients++) owns_video = fresh;
    return true;
}

// Both preparation workers and main-thread popup construction can call
// this. Every worker joins before releasing its owning window.
void rune_linux_video_egl(EGLDisplay display) {
    if (!owns_video || display == EGL_NO_DISPLAY) return;
    pthread_mutex_lock(&video_lock);
    struct VideoEGLDisplay *known = video_displays;
    while (known && known->display != display) known = known->next;
    if (!known) {
        struct VideoEGLDisplay *entry = malloc(sizeof *entry);
        if (entry) {
            *entry = (struct VideoEGLDisplay){display, video_displays};
            video_displays = entry;
        }
    }
    pthread_mutex_unlock(&video_lock);
}

static void end_video(void) {
    if (!video_clients) return;
    if (!--video_clients) {
        // All Rune GL contexts, native windows and shared popup surfaces
        // have been released. The SDL display must still be connected here.
        while (video_displays) {
            struct VideoEGLDisplay *entry = video_displays;
            video_displays = entry->next;
            eglTerminate(entry->display);
            free(entry);
        }
#ifdef SDL_VIDEO_DRIVER_WAYLAND
        struct wl_display *display = teardown_display;
        teardown_display = NULL;
        if (rune_linux_wayland_display_alive(display)) {
            (void)rune_wayland_sync_display(display, RuneWaylandSyncTimeoutMs);
            rune_linux_wayland_mark_display_dead(display);
        }
#endif
        owns_video = false;
    }
    SDL_QuitSubSystem(SDL_INIT_VIDEO);
}

uint32_t rune_linux_group_begin(void) {
    if (!begin_video()) return 0;
    group_wake_type = SDL_RegisterEvents(1);
    if (group_wake_type == (uint32_t)-1) {
        end_video();
        group_wake_type = 0;
        SDL_SetError("No SDL event ID available for window wakes");
    }
    return group_wake_type;
}

void rune_linux_group_end(void) {
    rune_linux_display_wake_on_read(false);
    rune_linux_release_input_region();
    group_wake_type = 0;
    end_video();
}

static RuneLinuxWindow *fail_open(RuneLinuxWindow *host) {
    char error[512];
    SDL_strlcpy(error, SDL_GetError(), sizeof error);
    rune_linux_close(host);
    SDL_SetError("%s", error);
    return NULL;
}

static void apply_size_limits(SDL_Window *window, const RuneLinuxWindowOptions *options) {
    // SDL2 rejects zero limits. A fresh window already has no maximum.
    if (options->minWidth > 0 && options->minHeight > 0)
        SDL_SetWindowMinimumSize(window, options->minWidth, options->minHeight);
    if (options->maxWidth > 0 && options->maxHeight > 0)
        SDL_SetWindowMaximumSize(window, options->maxWidth, options->maxHeight);
}

static int logical_dimension(uint32_t physical, int logical, int pixels) {
    double points = pixels > 0 ? (double)physical * logical / pixels : physical;
    return (int)SDL_clamp(points + 0.5, 1.0, (double)INT_MAX);
}

static void drawable_size(SDL_Window *window, int *width, int *height) {
#if SDL_VERSION_ATLEAST(2, 26, 0)
    SDL_GetWindowSizeInPixels(window, width, height);
#else
    SDL_GL_GetDrawableSize(window, width, height);
#endif
}

static void configure_desktop_gl(void) {
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 3);
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 3);
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_CORE);
    SDL_GL_SetAttribute(SDL_GL_DOUBLEBUFFER, 1);
    SDL_GL_SetAttribute(SDL_GL_RED_SIZE, 8);
    SDL_GL_SetAttribute(SDL_GL_GREEN_SIZE, 8);
    SDL_GL_SetAttribute(SDL_GL_BLUE_SIZE, 8);
    SDL_GL_SetAttribute(SDL_GL_ALPHA_SIZE, 8);
}

static RuneLinuxWindow *open_window(const char *title, RuneLinuxWindowOptions options, bool cpu) {
    RuneLinuxWindow *host = calloc(1, sizeof *host);
    if (!host) { SDL_OutOfMemory(); return NULL; }
    if (!begin_video()) { free(host); return NULL; }
    if (!cpu) {
        rune_cpu_gpu_end();
        configure_desktop_gl();
    }
    Uint32 flags = (cpu ? 0 : SDL_WINDOW_OPENGL) | SDL_WINDOW_ALLOW_HIGHDPI | SDL_WINDOW_HIDDEN;
    // Both SDL drivers advertise min == max for a fixed-size window. Leave its
    // real limits unset until it has mapped and submitted its first buffer.
    host->options = options;
    host->float_on_open = options.floatOnOpen && !options.fullScreen ? float_fixed : float_done;
    if (options.resizable && host->float_on_open == float_done) flags |= SDL_WINDOW_RESIZABLE;
    if (options.borderless) flags |= SDL_WINDOW_BORDERLESS;
    if (options.alwaysOnTop) flags |= SDL_WINDOW_ALWAYS_ON_TOP;
    if (options.maximized) flags |= SDL_WINDOW_MAXIMIZED;
    if (options.fullScreen) flags |= SDL_WINDOW_FULLSCREEN_DESKTOP;
    // Allocate the first GL drawable at the bounded size, before SDL applies resize hints.
    int width = options.width, height = options.height;
    if (host->float_on_open == float_done) {
        width = SDL_max(width, options.minWidth);
        height = SDL_max(height, options.minHeight);
        if (options.maxWidth > 0 && options.maxHeight > 0) {
            width = SDL_min(width, options.maxWidth);
            height = SDL_min(height, options.maxHeight);
        }
    }
    if (cpu) {
        host->window = rune_cpu_create_window(title, width, height, flags);
    } else if (!try_alpha_drawable(title, width, height, flags, &host->window, &host->context, &host->alpha)) {
        host->window = SDL_CreateWindow(title, SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED,
                                        width, height, flags);
    }
    if (!host->window) return fail_open(host);
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    // Register before the CPU presenter or any other borrowed holder binds.
    // Sibling windows share the SDL video lifetime, including failed opens.
    if (!teardown_display && rune_linux_is_wayland()) {
        SDL_SysWMinfo info = {0};
        SDL_VERSION(&info.version);
        if (SDL_GetWindowWMInfo(host->window, &info) && info.subsystem == SDL_SYSWM_WAYLAND) {
            teardown_display = info.info.wl.display;
            if (!rune_linux_wayland_mark_display_live(teardown_display)) {
                SDL_SetError("Cannot register Wayland display");
                return fail_open(host);
            }
        }
    }
#endif
    rune_linux_sync_utf8_title(host->window, title);
    if (options.physicalWidth && options.physicalHeight) {
        int w, h, pw, ph;
        SDL_GetWindowSize(host->window, &w, &h);
        drawable_size(host->window, &pw, &ph);
        SDL_SetWindowSize(host->window, logical_dimension(options.physicalWidth, w, pw),
                          logical_dimension(options.physicalHeight, h, ph));
    }
    if (cpu) {
        host->cpu = rune_cpu_frames_create(host->window);
        if (!host->cpu) {
            SDL_SetError("Native CPU presentation is unavailable for this SDL visual");
            return fail_open(host);
        }
    } else {
        if (!host->context) host->context = SDL_GL_CreateContext(host->window);
        if (!host->context) return fail_open(host);
    }
    host->id = SDL_GetWindowID(host->window);
    SDL_SetWindowData(host->window, "RuneLinuxWindow", host);
    host->wake = group_wake_type ? group_wake_type : SDL_RegisterEvents(1);
    if (host->wake == (Uint32)-1) { SDL_SetError("No available SDL event IDs"); return fail_open(host); }
    if (!cpu) rune_linux_set_vsync(host, true);
    if (host->float_on_open == float_done) apply_size_limits(host->window, &options);
#if SDL_VERSION_ATLEAST(2, 0, 22)
    SDL_SetHint(SDL_HINT_IME_SUPPORT_EXTENDED_TEXT, "1");
#endif
    SDL_StartTextInput();
    host->observes_wayland_input = SDL_strcmp(SDL_GetCurrentVideoDriver(), "wayland") == 0;
    if (host->observes_wayland_input && wayland_windows++ == 0) {
        wayland_video_thread = true;
        rune_wayland_text_input_open(host->window);
        SDL_AddEventWatch(mark_native_input, NULL);
    }
    host->resize_sync = rune_x11_resize_open(host->window);
    rune_notify_linux_window_opened(host->id, host->wake, rune_linux_wake);
    if (options.visible) rune_linux_show(host);
    return host;
}

RuneLinuxWindow *rune_linux_open(const char *title, RuneLinuxWindowOptions options) {
    return open_window(title, options, false);
}
RuneLinuxWindow *rune_linux_open_cpu(const char *title, RuneLinuxWindowOptions options) {
    return open_window(title, options, true);
}
RuneLinuxCPUFrames *rune_linux_cpu_frames(RuneLinuxWindow *host) { return host ? host->cpu : NULL; }
bool rune_linux_cpu_has_alpha(const RuneLinuxWindow *host) { return host && host->cpu && host->cpu->has_alpha; }
bool rune_linux_cpu_explicit_sync(const RuneLinuxWindow *host) { return host && host->cpu && host->cpu->explicit_sync; }
void rune_linux_trim_cpu_frames(RuneLinuxWindow *host) { if (host) rune_cpu_frames_trim(host->cpu); }

const char *rune_linux_error(void) { return SDL_GetError(); }
static void cancel_float_frame(RuneLinuxWindow *host) {
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    if (host->float_frame) {
        if (rune_linux_wayland_display_alive(teardown_display)) wl_callback_destroy(host->float_frame);
        host->float_frame = NULL;
    }
#endif
    if (host->float_on_open == float_owed) host->float_on_open = float_fixed;
}

void rune_linux_close(RuneLinuxWindow *host) {
    cancel_float_frame(host);
    if (host->window && rune_linux_is_x11()) rune_linux_x11_raw_motion(host, 0);
    rune_x11_resize_close(host->resize_sync);
    if (host->observes_wayland_input && !--wayland_windows) {
        SDL_DelEventWatch(mark_native_input, NULL);
        rune_wayland_text_input_close();
        wayland_video_thread = false;
    }
    rune_notify_linux_window_closed(host->id);
    rune_linux_refresh_frame_input(host->window, true);
    if (!group_wake_type) rune_linux_release_input_region();
    rune_cpu_frames_destroy(host->cpu);
    if (host->context) SDL_GL_DeleteContext(host->context);
    close_alpha_drawable(&host->alpha);
    if (host->window) SDL_DestroyWindow(host->window);
    SDL_free(host->app_id);
    free(host);
    end_video();
}
void *rune_linux_gl_proc(const char *name) {
    return rune_cpu_gpu_current() ? rune_linux_gpu_proc(name) : SDL_GL_GetProcAddress(name);
}
static void (*clear_foreign_context)(void);
void rune_linux_register_gl_reset(void (*reset)(void)) { clear_foreign_context = reset; }
bool rune_linux_make_current(RuneLinuxWindow *host) {
    if (!host || (!host->context && (!host->cpu || !host->cpu->gpu))) return false;
    if (clear_foreign_context) clear_foreign_context();
    if (host->cpu) {
        int pw, ph;
        drawable_size(host->window, &pw, &ph);
        return rune_cpu_gpu_begin(host->cpu, pw, ph);
    }
    rune_cpu_gpu_end();
    return SDL_GL_MakeCurrent(host->window, host->context) == 0 && bind_alpha_drawable(&host->alpha);
}
void rune_linux_release_gl(RuneLinuxWindow *host) {
    if (!host || host->cpu || !host->window) return;
    if (clear_foreign_context) clear_foreign_context();
    rune_cpu_gpu_end();
    if (host->context) {
        SDL_GL_DeleteContext(host->context);
        host->context = NULL;
    }
}
bool rune_linux_recreate_gl(RuneLinuxWindow *host, bool vsync) {
    if (!host || host->cpu || !host->window) return false;
    rune_linux_release_gl(host);
    configure_desktop_gl();
    host->context = SDL_GL_CreateContext(host->window);
    if (!host->context) return false;
    if (!rebind_alpha_context(&host->alpha)) {
        SDL_GL_DeleteContext(host->context);
        host->context = NULL;
        SDL_SetError("The replacement context could not bind the X11 alpha drawable");
        return false;
    }
    rune_linux_set_vsync(host, vsync);
    return rune_linux_make_current(host);
}

#ifdef SDL_VIDEO_DRIVER_WAYLAND
static void float_frame_ready(void *data, struct wl_callback *callback, uint32_t timestamp) {
    (void)timestamp;
    RuneLinuxWindow *host = data;
    host->float_frame = NULL;
    wl_callback_destroy(callback);
    if (host->float_on_open == float_owed) rune_linux_wake(host->id, host->wake);
}
#endif

// A compositor may merge consecutive commits before mapping the surface.
// Unlike a successful swap, wl_surface.frame proves the fixed-size mapping
// commit has reached the compositor. SDL dispatches the default queue.
static bool prepare_float_frame(RuneLinuxWindow *host) {
    if (host->float_on_open != float_fixed || !rune_linux_is_shown(host)) return false;
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    if (rune_linux_is_wayland()) {
        SDL_SysWMinfo info = {0};
        SDL_VERSION(&info.version);
        if (SDL_GetWindowWMInfo(host->window, &info) && info.subsystem == SDL_SYSWM_WAYLAND &&
            info.info.wl.surface && rune_linux_wayland_display_alive(info.info.wl.display)) {
            static const struct wl_callback_listener listener = { .done = float_frame_ready };
            host->float_frame = wl_surface_frame(info.info.wl.surface);
            if (host->float_frame && wl_callback_add_listener(host->float_frame, &listener, host) < 0)
                cancel_float_frame(host);
        }
    }
#endif
    return true;
}

bool rune_linux_float_ready(RuneLinuxWindow *host) {
    if (!host || host->float_on_open != float_owed) return false;
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    if (host->float_frame) return false;
#endif
    return rune_linux_is_shown(host);
}

bool rune_linux_float_paint(RuneLinuxWindow *host) {
    if (!rune_linux_float_ready(host)) return false;
    host->float_on_open = float_done;
    SDL_SetWindowResizable(host->window, host->options.resizable ? SDL_TRUE : SDL_FALSE);
    apply_size_limits(host->window, &host->options);
    if (host->aspect_numerator)
        rune_linux_sync_aspect_hint(host->window, host->aspect_numerator, host->aspect_denominator);
    return true;
}

static void submitted_float_frame(RuneLinuxWindow *host, bool presented) {
    if (presented) {
        host->float_on_open = float_owed;
        if (rune_linux_float_ready(host)) rune_linux_wake(host->id, host->wake);
    } else {
        cancel_float_frame(host);
    }
}

int32_t rune_linux_cpu_present(RuneLinuxWindow *host, const uint8_t *pixels, int32_t width, int32_t height,
                               int32_t stride, const uint32_t *rects, uint32_t count, bool opaque) {
    if (!host) return -1;
    bool mapping = prepare_float_frame(host);
    int32_t result = rune_cpu_frames_present(host->cpu, pixels, width, height, stride, rects, count, opaque);
    if (mapping) submitted_float_frame(host, result == 1);
    return result;
}

bool rune_linux_present(RuneLinuxWindow *host) {
    bool mapping = prepare_float_frame(host);
    bool presented;
    if (host->cpu) {
        presented = rune_cpu_gpu_swap(host->cpu);
    } else {
        // SDL2 exposes swap failures through the thread's error string.
        SDL_ClearError();
        swap_window(host->window, &host->alpha);
        presented = !*SDL_GetError();
    }
    if (mapping) submitted_float_frame(host, presented);
    return presented;
}

bool rune_linux_present_paced(const RuneLinuxWindow *host) {
    return (!host->cpu || host->cpu->gpu) && host->swap_paced;
}

void rune_linux_resize_ack(RuneLinuxWindow *host, int32_t hi, uint32_t lo) {
    if (host) rune_x11_resize_ack(host->resize_sync, hi, lo);
}

bool rune_linux_is_x11(void) {
    const char *name = SDL_GetCurrentVideoDriver();
    return name && SDL_strcmp(name, "x11") == 0;
}

bool rune_linux_is_wayland(void) {
    const char *name = SDL_GetCurrentVideoDriver();
    return name && SDL_strcmp(name, "wayland") == 0;
}

void rune_linux_set_vsync(RuneLinuxWindow *host, bool enabled) {
    // On X11 the alpha window has a GLX drawable of its own. The swap
    // interval must be applied while that drawable is current.
    if (!host || !rune_linux_make_current(host)) return;
    if (host->cpu) {
        host->swap_paced = rune_cpu_gpu_interval(host->cpu, enabled);
        return;
    }
    SDL_GL_SetSwapInterval(enabled ? 1 : 0);
    host->swap_paced = SDL_GL_GetSwapInterval() != 0;
}

int32_t rune_linux_refresh_hz(RuneLinuxWindow *host) {
    const uint32_t now = SDL_GetTicks();
    if (host->refresh_generation == display_generation && now - host->refresh_checked < 1000)
        return host->refresh_hz;
    const int display = SDL_GetWindowDisplayIndex(host->window);
    SDL_DisplayMode mode;
    host->refresh_hz = display >= 0 && SDL_GetCurrentDisplayMode(display, &mode) == 0 ? mode.refresh_rate : 0;
    host->refresh_generation = display_generation;
    host->refresh_checked = now;
    return host->refresh_hz;
}
uint32_t rune_linux_id(RuneLinuxWindow *host) { return host->id; }
bool rune_linux_drag_target_topmost(RuneLinuxWindow *host) {
    return host && host->window && (SDL_GetWindowFlags(host->window) & SDL_WINDOW_ALWAYS_ON_TOP);
}
bool rune_linux_drag_target_visible(RuneLinuxWindow *host) {
    return rune_linux_is_shown(host) && !host->click_through && !host->opacity_zero;
}
bool rune_linux_is_shown(RuneLinuxWindow *host) {
    if (!host || !host->window) return false;
    const Uint32 flags = SDL_GetWindowFlags(host->window);
    return (flags & SDL_WINDOW_SHOWN) && !(flags & (SDL_WINDOW_HIDDEN | SDL_WINDOW_MINIMIZED));
}
bool rune_linux_is_minimized(RuneLinuxWindow *host) {
    if (!host || !host->window) return false;
    const Uint32 flags = SDL_GetWindowFlags(host->window);
    return (flags & SDL_WINDOW_MINIMIZED) && !(flags & SDL_WINDOW_HIDDEN);
}
uint32_t rune_linux_wake_type(RuneLinuxWindow *host) { return host->wake; }
static bool push_wake(uint32_t id, uint32_t type, int32_t code) {
    SDL_Event event = {0};
    event.type = type;
    event.user.windowID = id;
    event.user.code = code;
    if (SDL_PushEvent(&event) != 1) return false;
    display_event_pushed();
    return true;
}

void rune_linux_wake(uint32_t id, uint32_t type) { push_wake(id, type, 0); }

// App inbox notifications are not Expose events. The Swift host decides
// whether the queued work asks for pixels after it drains the inbox.
bool rune_linux_app_wake(uint32_t id, uint32_t type) { return push_wake(id, type, app_wake_code); }

void rune_linux_relative_motion(uint32_t id, uint32_t type, double dx, double dy, int logical) {
    if (!(dx || dy) || !id || !type) return;
    SDL_Event event = {0};
    struct RelativeMotion motion = {
        .type = type, .window_id = id, .code = relative_code,
        .x = (float)dx, .y = (float)dy, .logical = logical
    };
    SDL_memcpy(event.padding, &motion, sizeof motion);
    SDL_PushEvent(&event);
}

void rune_linux_native_touch(uint32_t window_id, uint32_t seat, int32_t finger, int32_t phase, double x, double y) {
    SDL_Window *sdl = SDL_GetWindowFromID(window_id);
    RuneLinuxWindow *host = sdl ? SDL_GetWindowData(sdl, "RuneLinuxWindow") : NULL;
    if (!host || phase < 0 || phase > 3) return;
    SDL_Event event = {0};
    const struct NativeTouchEvent contact = {
        .type = host->wake, .window_id = window_id, .code = touch_code + phase,
        .seat = seat, .finger = finger, .x = (float)x, .y = (float)y
    };
    SDL_memcpy(event.padding, &contact, sizeof contact);
    SDL_PushEvent(&event);
}
void rune_linux_size(RuneLinuxWindow *host, int *w, int *h, int *pixelW, int *pixelH) {
    SDL_GetWindowSize(host->window, w, h);
    drawable_size(host->window, pixelW, pixelH);
}
void rune_linux_set_app_icon(RuneLinuxWindow *host, const uint8_t *rgba) {
    if (!host || !host->window || !rgba) return;
    SDL_Surface *image = SDL_CreateRGBSurfaceWithFormatFrom((void *)rgba, 256, 256, 32, 256 * 4, SDL_PIXELFORMAT_RGBA32);
    if (!image) return;
    SDL_SetWindowIcon(host->window, image);
    SDL_FreeSurface(image);
}

void rune_linux_set_title(RuneLinuxWindow *host, const char *title) {
    SDL_SetWindowTitle(host->window, title);
    rune_linux_sync_utf8_title(host->window, title);
}
void rune_linux_set_size(RuneLinuxWindow *host, int w, int h) { SDL_SetWindowSize(host->window, w, h); }
void rune_linux_set_aspect_ratio(RuneLinuxWindow *host, int numerator, int denominator) {
    if (!host || !host->window) return;
    if (numerator <= 0 || denominator <= 0) numerator = denominator = 0;
    if (host->aspect_numerator == numerator && host->aspect_denominator == denominator) return;
    host->aspect_numerator = numerator;
    host->aspect_denominator = denominator;
    rune_linux_sync_aspect_hint(host->window, numerator, denominator);
}

void rune_linux_set_size_limits(RuneLinuxWindow *host, int min_w, int min_h, int max_w, int max_h) {
    // SDL2 only accepts strictly positive bounds. Release an earlier
    // minimum before imposing a potentially smaller maximum.
    if (host->float_on_open != float_done) {
        host->options.minWidth = min_w;
        host->options.minHeight = min_h;
        host->options.maxWidth = max_w;
        host->options.maxHeight = max_h;
        return;
    }
    SDL_SetWindowMinimumSize(host->window, 1, 1);
    SDL_SetWindowMaximumSize(host->window, max_w > 0 ? max_w : 65535, max_h > 0 ? max_h : 65535);
    SDL_SetWindowMinimumSize(host->window, min_w > 0 ? min_w : 1, min_h > 0 ? min_h : 1);
    if (host->aspect_numerator)
        rune_linux_sync_aspect_hint(host->window, host->aspect_numerator, host->aspect_denominator);
}

int rune_linux_desktop_pointer(int *x, int *y) {
    const char *driver = SDL_GetCurrentVideoDriver();
    if (!driver || SDL_strcmp(driver, "x11") != 0) return 0;
    SDL_GetGlobalMouseState(x, y);
    return 1;
}
void rune_linux_center(RuneLinuxWindow *host) { SDL_SetWindowPosition(host->window, SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED); }
static void publish_app_id(RuneLinuxWindow *host) {
    if (!host->app_id) return;
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (!SDL_GetWindowWMInfo(host->window, &info)) return;
#ifdef SDL_VIDEO_DRIVER_X11
    if (info.subsystem == SDL_SYSWM_X11) {
        XClassHint hint = {host->app_id, host->app_id};
        XSetClassHint(info.info.x11.display, info.info.x11.window, &hint);
        return;
    }
#endif
#if defined(SDL_VIDEO_DRIVER_WAYLAND) && SDL_VERSION_ATLEAST(2, 0, 22)
    if (info.subsystem == SDL_SYSWM_WAYLAND && info.info.wl.xdg_toplevel) {
        /* xdg_toplevel.set_app_id is request 3 since version 1. The SDL
           window owns the proxy and recreates it for each show. */
        enum { XdgToplevelSetAppID = 3 };
        wl_proxy_marshal((struct wl_proxy *)info.info.wl.xdg_toplevel, XdgToplevelSetAppID, host->app_id);
    }
#endif
}

void rune_linux_set_app_id(RuneLinuxWindow *host, const char *app_id) {
    if (!host || !app_id || !*app_id) return;
    char *owned = SDL_strdup(app_id);
    if (!owned) return;
    SDL_free(host->app_id);
    host->app_id = owned;
    /* X11 window managers consume WM_CLASS at map time. A hidden Wayland
       window has no live xdg_toplevel yet. */
    if (!rune_linux_is_wayland() || (SDL_GetWindowFlags(host->window) & SDL_WINDOW_SHOWN)) {
        publish_app_id(host);
    }
}

void rune_linux_show(RuneLinuxWindow *host) {
    SDL_ShowWindow(host->window);
    // SDL2 creates the xdg_toplevel on ShowWindow. Size hints sent to the
    // hidden SDL window do not reach that role before its first buffer.
    if (rune_linux_is_wayland()) {
        publish_app_id(host);
        int w, h;
        SDL_GetWindowMinimumSize(host->window, &w, &h);
        // Setting either hint publishes both. A fixed SDL window advertises
        // its current width and height for both bounds.
        SDL_SetWindowMinimumSize(host->window, SDL_max(1, w), SDL_max(1, h));
    }
}
void rune_linux_hide(RuneLinuxWindow *host) {
    cancel_float_frame(host);
    SDL_HideWindow(host->window);
}
bool rune_linux_focus_shown(RuneLinuxWindow *host) {
    if (!host || !(SDL_GetWindowFlags(host->window) & SDL_WINDOW_SHOWN)) return false;
    rune_linux_focus(host);
    return true;
}
// Keep explicit pass-through independent of opacity. Reapplying an explicit
// request also repairs an X11 input shape after the WM reparents our window.
int rune_linux_click_through(RuneLinuxWindow *host, int on) {
    if (!host || !rune_linux_set_input_region(host, on || host->opacity_zero)) return 0;
    host->click_through = on != 0;
    return 1;
}

int rune_linux_zero_opacity(RuneLinuxWindow *host, int zero) {
    if (!host) return 0;
    if (host->opacity_zero == (zero != 0)) return 1;
    if (!rune_linux_set_input_region(host, zero || host->click_through)) return 0;
    host->opacity_zero = zero != 0;
    return 1;
}

void rune_linux_focus(RuneLinuxWindow *host) {
    rune_linux_activate(host, NULL);
}
void rune_linux_activate(RuneLinuxWindow *host, const char *activation_token) {
    // Activation may be the first reveal of a deferred Wayland toplevel.
    // Publish the same size hints as a non-activating reveal before raising.
    if (SDL_GetWindowFlags(host->window) & SDL_WINDOW_HIDDEN) rune_linux_show(host);
    rune_linux_activate_notification_window(host->window, activation_token);
}
void rune_linux_restore_if_minimized(RuneLinuxWindow *host) {
    if (host && (SDL_GetWindowFlags(host->window) & SDL_WINDOW_MINIMIZED)) SDL_RestoreWindow(host->window);
}
void rune_linux_minimize(RuneLinuxWindow *host) {
    // The host checks the button and resizability using the app's original
    // options. A client-drawn title bar also uses SDL_WINDOW_BORDERLESS.
    if (rune_linux_is_shown(host) && !host->click_through) SDL_MinimizeWindow(host->window);
}
void rune_linux_topmost(RuneLinuxWindow *host, bool on) { SDL_SetWindowAlwaysOnTop(host->window, on ? SDL_TRUE : SDL_FALSE); }
void rune_linux_flash(RuneLinuxWindow *host, bool on) { SDL_FlashWindow(host->window, on ? SDL_FLASH_UNTIL_FOCUSED : SDL_FLASH_CANCEL); }
void rune_linux_free(void *data) { SDL_free(data); }

static unsigned translate_modifiers(unsigned m) {
    return (m & KMOD_SHIFT ? RuneLinuxShift : 0) | (m & KMOD_CTRL ? RuneLinuxControl : 0)
        | (m & KMOD_ALT ? RuneLinuxAlt : 0) | (m & KMOD_GUI ? RuneLinuxSuper : 0)
        | (m & KMOD_MODE ? RuneLinuxAltGr : 0)
        | (m & KMOD_CAPS ? RuneLinuxCapsLock : 0) | (m & KMOD_NUM ? RuneLinuxNumLock : 0)
#if SDL_VERSION_ATLEAST(2, 0, 18)
        | (m & KMOD_SCROLL ? RuneLinuxScrollLock : 0)
#endif
        ;
}

/* SDL2 reports the physical right Alt bit even when the active layout uses it
   as a level selector. Consult the native keymap once per press or map change. */
static bool right_alt_is_altgr(const SDL_KeyboardEvent *key) {
    if (!(key->keysym.mod & KMOD_RALT) && key->keysym.scancode != SDL_SCANCODE_RALT) return false;
    SDL_Window *window = SDL_GetWindowFromID(key->windowID);
    RuneLinuxWindow *host = window ? SDL_GetWindowData(window, "RuneLinuxWindow") : NULL;
    if (!host || !resolve_altgr) return false;
    if (!(key->keysym.mod & KMOD_RALT)) {
        host->right_alt_held = false;
        return false;
    }
    if (!host->right_alt_held || host->keymap_generation != keymap_generation ||
        (key->keysym.scancode == SDL_SCANCODE_RALT && !key->repeat)) {
        host->right_alt_is_altgr = resolve_altgr(key->windowID) != 0;
        host->right_alt_held = true;
        host->keymap_generation = keymap_generation;
    }
    return host->right_alt_is_altgr;
}

static RuneLinuxEventKind translate_window(SDL_WindowEvent w, RuneLinuxEvent *out) {
    switch (w.event) {
    case SDL_WINDOWEVENT_CLOSE: return RuneLinuxClose;
    case SDL_WINDOWEVENT_ENTER:
        return RuneLinuxEnter;
    case SDL_WINDOWEVENT_EXPOSED:
        rune_linux_refresh_frame_input(SDL_GetWindowFromID(w.windowID), false);
        return RuneLinuxExposed;
    case SDL_WINDOWEVENT_SIZE_CHANGED:
#if SDL_VERSION_ATLEAST(2, 0, 18)
    case SDL_WINDOWEVENT_DISPLAY_CHANGED:
#endif
        ++display_generation;
        return RuneLinuxResized;
    case SDL_WINDOWEVENT_MOVED:
        ++display_generation;
        out->x = w.data1; out->y = w.data2;
        return RuneLinuxMoved;
    case SDL_WINDOWEVENT_LEAVE: return RuneLinuxLeave;
    case SDL_WINDOWEVENT_FOCUS_GAINED:
    case SDL_WINDOWEVENT_FOCUS_LOST:
        out->active = w.event == SDL_WINDOWEVENT_FOCUS_GAINED;
        rune_notify_linux_window_focus(w.windowID, out->active);
        return RuneLinuxFocus;
    case SDL_WINDOWEVENT_SHOWN:
    case SDL_WINDOWEVENT_RESTORED:
    case SDL_WINDOWEVENT_MAXIMIZED:
    case SDL_WINDOWEVENT_HIDDEN:
    case SDL_WINDOWEVENT_MINIMIZED:
        out->active = w.event != SDL_WINDOWEVENT_HIDDEN && w.event != SDL_WINDOWEVENT_MINIMIZED;
        if (out->active) rune_linux_refresh_frame_input(SDL_GetWindowFromID(w.windowID), false);
        rune_notify_linux_window_visible(w.windowID, out->active);
        return RuneLinuxVisibility;
    default: return RuneLinuxIgnored;
    }
}

static RuneLinuxEventKind translate(const SDL_Event *e, RuneLinuxEvent *out) {
    if (e->type == SDL_QUIT) return RuneLinuxQuit;
    if (e->type == SDL_SYSWMEVENT) return rune_x11_resize_message(e->syswm.msg, out);
    if (e->type >= SDL_USEREVENT) {
        out->windowID = e->user.windowID;
        if (e->type == group_wake_type && out->windowID == 0) return RuneLinuxWake;
        SDL_Window *window = SDL_GetWindowFromID(out->windowID);
        RuneLinuxWindow *host = window ? SDL_GetWindowData(window, "RuneLinuxWindow") : NULL;
        if (!host || e->type != host->wake) return RuneLinuxIgnored;
        if (e->user.code == relative_code) {
            struct RelativeMotion motion;
            SDL_memcpy(&motion, e->padding, sizeof motion);
            out->dx = motion.x; out->dy = motion.y;
            out->active = motion.logical != 0;
            return RuneLinuxRelativeMotion;
        }
        if (e->user.code >= touch_code && e->user.code <= touch_code + 3) {
            struct NativeTouchEvent contact;
            SDL_memcpy(&contact, e->padding, sizeof contact);
            out->touchDevice = contact.seat;
            out->fingerID = contact.finger;
            out->nativeTouch = true;
            out->x = contact.x; out->y = contact.y;
            return (RuneLinuxEventKind)(RuneLinuxTouchDown + (contact.code - touch_code));
        }
        char *token;
        if (rune_notify_linux_take_activation(out->windowID, &token)) {
            if (rune_linux_is_wayland()) {
                // Preserve the token until the Swift host has revealed the
                // window. Discovery and activation run on its private queue.
                out->text = token ? SDL_strdup(token) : NULL;
                free(token);
                return RuneLinuxNotificationActivation;
            }
            rune_linux_activate(host, token);
            free(token);
            return RuneLinuxWake;
        }
        return e->user.code == app_wake_code ? RuneLinuxAppWake : RuneLinuxWake;
    }
    out->modifiers = translate_modifiers(SDL_GetModState());
    switch (e->type) {
#if SDL_VERSION_ATLEAST(2, 0, 9)
    case SDL_DISPLAYEVENT:
        ++display_generation;
        return RuneLinuxDisplayChanged;
#endif
    case SDL_KEYMAPCHANGED:
        ++keymap_generation;
        return RuneLinuxIgnored;
    case SDL_WINDOWEVENT:
        out->windowID = e->window.windowID;
        return translate_window(e->window, out);
    case SDL_KEYDOWN:
    case SDL_KEYUP:
        out->windowID = e->key.windowID;
        out->code = e->key.keysym.sym; out->scan = e->key.keysym.scancode;
        out->modifiers = translate_modifiers(e->key.keysym.mod);
        if (right_alt_is_altgr(&e->key)) out->modifiers |= RuneLinuxAltGr;
        out->active = e->type == SDL_KEYDOWN; out->repeated = e->key.repeat != 0;
        return RuneLinuxKey;
    case SDL_TEXTINPUT:
        out->windowID = e->text.windowID;
        out->text = SDL_strdup(e->text.text);
        return RuneLinuxText;
    case SDL_TEXTEDITING:
        out->windowID = e->edit.windowID;
        out->text = SDL_strdup(e->edit.text); out->start = e->edit.start; out->length = e->edit.length;
        return RuneLinuxPreedit;
#if SDL_VERSION_ATLEAST(2, 0, 22)
    case SDL_TEXTEDITING_EXT:
        out->windowID = e->editExt.windowID;
        out->text = e->editExt.text; out->start = e->editExt.start; out->length = e->editExt.length;
        return RuneLinuxPreedit;
#endif
    case SDL_FINGERDOWN:
    case SDL_FINGERMOTION:
    case SDL_FINGERUP: {
        if (e->tfinger.touchId == SDL_MOUSE_TOUCHID) return RuneLinuxIgnored;
        if (has_native_touch && !SDL_memcmp(e->padding + sizeof(SDL_Event) - sizeof(native_finger_tag),
                                           &native_finger_tag, sizeof(native_finger_tag)) &&
            has_native_touch(e->tfinger.windowID)) return RuneLinuxIgnored;
        SDL_Window *window = SDL_GetWindowFromID(e->tfinger.windowID);
        if (!window) return RuneLinuxIgnored;
        int width, height;
        SDL_GetWindowSize(window, &width, &height);
        // SDL2 normalizes XI2 positions to the last pixel and Wayland positions to the window size.
        const char *driver = SDL_GetCurrentVideoDriver();
        if (driver && !SDL_strcmp(driver, "x11")) { --width; --height; }
        out->windowID = e->tfinger.windowID;
        out->touchDevice = e->tfinger.touchId;
        out->fingerID = e->tfinger.fingerId;
        out->touchPressure = e->tfinger.pressure;
        out->x = e->tfinger.x * width;
        out->y = e->tfinger.y * height;
        if (e->type == SDL_FINGERDOWN) return RuneLinuxTouchDown;
        return e->type == SDL_FINGERUP ? RuneLinuxTouchUp : RuneLinuxTouchMove;
    }
    case SDL_MOUSEMOTION:
        if (e->motion.which == SDL_TOUCH_MOUSEID) return RuneLinuxIgnored;
        out->windowID = e->motion.windowID;
        out->x = e->motion.x; out->y = e->motion.y;
        return RuneLinuxMotion;
    case SDL_MOUSEBUTTONDOWN:
    case SDL_MOUSEBUTTONUP:
        if (e->button.which == SDL_TOUCH_MOUSEID) return RuneLinuxIgnored;
        out->windowID = e->button.windowID;
        out->x = e->button.x; out->y = e->button.y; out->code = e->button.button;
        out->active = e->type == SDL_MOUSEBUTTONDOWN;
        return RuneLinuxButton;
    case SDL_MOUSEWHEEL: {
        out->windowID = e->wheel.windowID;
        out->active = wayland_windows && !SDL_memcmp(e->padding + sizeof(SDL_Event) - sizeof(native_wheel_tag),
                                                    &native_wheel_tag, sizeof(native_wheel_tag));
        // Like winit's X11/Wayland backends, positive deltas move content right/down.
        float sign = e->wheel.direction == SDL_MOUSEWHEEL_FLIPPED ? -1.f : 1.f;
        out->dx = -sign * e->wheel.preciseX; out->dy = sign * e->wheel.preciseY;
#if SDL_VERSION_ATLEAST(2, 26, 0)
        out->x = e->wheel.mouseX; out->y = e->wheel.mouseY;
#else
        int x, y; SDL_GetMouseState(&x, &y); out->x = x; out->y = y;
#endif
        return RuneLinuxWheel;
    }
    case SDL_DROPBEGIN:
    case SDL_DROPCOMPLETE:
    case SDL_DROPTEXT:
    case SDL_DROPFILE: {
        out->windowID = e->drop.windowID;
        int x, y; SDL_GetMouseState(&x, &y); out->x = x; out->y = y;
        if (e->type == SDL_DROPTEXT) {
            if (!e->drop.file || strnlen(e->drop.file, 4194305) > 4194304) {
                SDL_free(e->drop.file);
                return RuneLinuxIgnored;
            }
            out->text = e->drop.file;
            return RuneLinuxDropText;
        }
        if (e->type == SDL_DROPFILE) { out->text = e->drop.file; return RuneLinuxDropFile; }
        return e->type == SDL_DROPBEGIN ? RuneLinuxDropBegin : RuneLinuxDropEnd;
    }
    }
    return RuneLinuxIgnored;
}

int rune_linux_next_event(int timeoutMs, RuneLinuxEvent *out) {
    SDL_Event event;
    *out = (RuneLinuxEvent){0};
    collecting_input = true;
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    if (timeoutMs != 0 && display_wake_fd >= 0 && rune_linux_wayland_display_alive(teardown_display)) {
        int count = wait_display_event(teardown_display, timeoutMs, &event);
        collecting_input = false;
        if (count <= 0) return count;
        // Even an SDL-internal event can accompany work for an app queue.
        out->kind = translate(&event, out);
        return out->kind == RuneLinuxIgnored ? 0 : 1;
    }
#endif
    int got = timeoutMs < 0 ? SDL_WaitEvent(&event) :
              timeoutMs == 0 ? SDL_PollEvent(&event) : SDL_WaitEventTimeout(&event, timeoutMs);
    collecting_input = false;
    if (got == 0 && timeoutMs < 0) return -1;
    while (got) {
        out->kind = translate(&event, out);
        if (out->kind != RuneLinuxIgnored) return 1;
        collecting_input = true;
        got = SDL_PollEvent(&event);
        collecting_input = false;
    }
    return 0;
}
#endif

#if defined(__linux__) && !defined(__ANDROID__)
#include "CRuneLinux.h"
#include <SDL.h>
#include <SDL_syswm.h>
#include <X11/extensions/XInput2.h>
#include <errno.h>
#include <limits.h>
#include <math.h>
#include <poll.h>
#include <sys/eventfd.h>
#include <unistd.h>

// The window uses SDL's own Xlib connection. Raw motion is read on a
// separate connection and the observer never consumes another client's events.
static SDL_Window *x11_window(RuneLinuxWindow *host, SDL_SysWMinfo *info) {
    SDL_Window *window = host ? SDL_GetWindowFromID(rune_linux_id(host)) : NULL;
    SDL_VERSION(&info->version);
    if (!window || !SDL_GetWindowWMInfo(window, info) || info->subsystem != SDL_SYSWM_X11) return NULL;
    return window;
}

// A drag owner can hold the pointer grab on another connection. SDL's
// cached mouse location is then relative to its last focused window.
int rune_linux_x11_drop_point(RuneLinuxWindow *host, float *x, float *y) {
    SDL_SysWMinfo info;
    if (!x || !y || !x11_window(host, &info)) return 0;
    Window root, child;
    unsigned mask;
    int screen_x, screen_y, local_x, local_y;
    if (!XQueryPointer(info.info.x11.display, info.info.x11.window, &root, &child,
                       &screen_x, &screen_y, &local_x, &local_y, &mask)) return 0;
    int width, height, px, py;
    rune_linux_size(host, &width, &height, &px, &py);
    if (width <= 0 || height <= 0 || px <= 0 || py <= 0) return 0;
    *x = (float)((double)local_x * width / px);
    *y = (float)((double)local_y * height / py);
    return 1;
}

int rune_linux_x11_pointer_position(RuneLinuxWindow *host, double x, double y) {
    SDL_SysWMinfo info;
    if (!x11_window(host, &info) || !isfinite(x) || !isfinite(y)) return 0;
    int width, height, px, py;
    rune_linux_size(host, &width, &height, &px, &py);
    if (width <= 0 || height <= 0 || px <= 0 || py <= 0) return 0;
    x = round(x * px / width);
    y = round(y * py / height);
    // XWarpPointer transports signed 16-bit coordinates.
    if (x < SHRT_MIN || x > SHRT_MAX || y < SHRT_MIN || y > SHRT_MAX) return 0;
    Display *display = info.info.x11.display;
    if (!XWarpPointer(display, None, info.info.x11.window, 0, 0, 0, 0, (int)x, (int)y)) return 0;
    XFlush(display);
    return 1;
}

int rune_linux_x11_pointer_grab(RuneLinuxWindow *host, int mode) {
    SDL_SysWMinfo info;
    SDL_Window *window = x11_window(host, &info);
    if (!window || (mode != 0 && mode != 1)) return 0;
    // X11 cannot lock. The shared negotiation retries a lock as confinement.
#if SDL_VERSION_ATLEAST(2, 0, 16)
    SDL_SetWindowMouseGrab(window, mode ? SDL_TRUE : SDL_FALSE);
    return SDL_GetWindowMouseGrab(window) == (mode ? SDL_TRUE : SDL_FALSE);
#else
    SDL_SetWindowGrab(window, mode ? SDL_TRUE : SDL_FALSE);
    return SDL_GetWindowGrab(window) == (mode ? SDL_TRUE : SDL_FALSE);
#endif
}

struct RawMotion {
    Display *display;
    int opcode, stop;
    uint32_t window_id, wake_type;
    SDL_Thread *thread;
};

static int SDLCALL read_motion(void *opaque) {
    struct RawMotion *watch = opaque;
    struct pollfd fds[] = {
        {ConnectionNumber(watch->display), POLLIN, 0}, {watch->stop, POLLIN, 0}
    };
    for (;;) {
        int ready = poll(fds, 2, XEventsQueued(watch->display, QueuedAlready) ? 0 : -1);
        if (ready < 0 && errno == EINTR) continue;
        if (ready < 0 || fds[1].revents || (fds[0].revents & (POLLNVAL | POLLERR | POLLHUP))) break;
        for (int budget = 64; budget && XPending(watch->display); --budget) {
            XEvent event;
            XNextEvent(watch->display, &event);
            XGenericEventCookie *cookie = &event.xcookie;
            if (event.type != GenericEvent || cookie->extension != watch->opcode ||
                cookie->evtype != XI_RawMotion || !XGetEventData(watch->display, cookie)) continue;
            const XIRawEvent *raw = cookie->data;
            double delta[2] = {0, 0};
            if (raw && raw->raw_values && raw->valuators.mask_len > 0 && raw->valuators.mask) {
                const double *values = raw->raw_values;
                for (int axis = 0; axis < 2; ++axis) {
                    if (XIMaskIsSet(raw->valuators.mask, axis)) delta[axis] = *values++;
                }
            }
            XFreeEventData(watch->display, cookie);
            rune_linux_relative_motion(watch->window_id, watch->wake_type, delta[0], delta[1], 0);
        }
    }
    return 0;
}

static void release_motion(struct RawMotion *watch) {
    if (watch->thread) {
        const uint64_t signal = 1;
        while (write(watch->stop, &signal, sizeof signal) < 0 && errno == EINTR) {}
        SDL_WaitThread(watch->thread, NULL);
    }
    if (watch->stop >= 0) close(watch->stop);
    if (watch->display) XCloseDisplay(watch->display);
    SDL_free(watch);
}

int rune_linux_x11_raw_motion(RuneLinuxWindow *host, int wanted) {
    const char *key = "RuneX11Motion";
    SDL_SysWMinfo info;
    SDL_Window *window = x11_window(host, &info);
    if (!window) return 0;
    struct RawMotion *watch = SDL_GetWindowData(window, key);
    if (!wanted) {
        if (watch) {
            SDL_SetWindowData(window, key, NULL);
            release_motion(watch);
        }
        return 1;
    }
    if (watch) return 1;
    watch = SDL_calloc(1, sizeof *watch);
    if (!watch) return 0;
    watch->window_id = rune_linux_id(host);
    watch->wake_type = rune_linux_wake_type(host);
    watch->stop = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    Display *display = watch->display = XOpenDisplay(DisplayString(info.info.x11.display));
    // XI 2.1 delivers raw movement even while the SDL connection owns a grab.
    int first, error, major = 2, minor = 1;
    unsigned char mask[XIMaskLen(XI_RawMotion)] = {0};
    XISetMask(mask, XI_RawMotion);
    XIEventMask request = { XIAllMasterDevices, sizeof mask, mask };
    if (watch->stop < 0 || !display ||
        !XQueryExtension(display, "XInputExtension", &watch->opcode, &first, &error) ||
        XIQueryVersion(display, &major, &minor) != Success ||
        XISelectEvents(display, DefaultRootWindow(display), &request, 1) != Success) goto fail;
    XSync(display, False);
    watch->thread = SDL_CreateThread(read_motion, "rune-x11-motion", watch);
    if (!watch->thread) goto fail;
    SDL_SetWindowData(window, key, watch);
    if (SDL_GetWindowData(window, key) != watch) goto fail;
    return 1;
fail:
    release_motion(watch);
    return 0;
}
#endif

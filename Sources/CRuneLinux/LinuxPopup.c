#if defined(__linux__) && !defined(__ANDROID__)
/* Shared SDL host integration for native X11 and Wayland popups. Their EGL
 * contexts never borrow the parent's GL state or share application resources. */
#include "LinuxPopupWaylandInternal.h"
#include "LinuxEvdevKeys.h"
#include "LinuxVideoSession.h"
#include <xkbcommon/xkbcommon.h>
#include <limits.h>
#include <math.h>
#include <errno.h>
#include <poll.h>
#include <pthread.h>
#include <sys/eventfd.h>
#include <unistd.h>

/* Wait only for readiness. All Xlib and Wayland dispatch stays on the UI
 * thread. A turn must rearm the watch before it can post another SDL wake. */
struct PopupWatch {
    int fd, rearm, stop;
    uint32_t id, wake;
    pthread_t thread;
};

static void *watch_ready(void *data) {
    struct PopupWatch *watch = data;
    struct pollfd fds[2] = { { .fd = watch->stop, .events = POLLIN },
                             { .fd = watch->fd, .events = POLLIN } };
    for (;;) {
        if (poll(fds, 2, -1) < 0) { if (errno == EINTR) continue; break; }
        if (fds[0].revents) break;
        if (!fds[1].revents) continue;
        if (fds[1].fd == watch->rearm) {
            eventfd_t ignored;
            if (eventfd_read(watch->rearm, &ignored) < 0 && errno != EAGAIN) break;
            fds[1].fd = watch->fd;
        } else {
            rune_linux_wake(watch->id, watch->wake);
            if (fds[1].revents & (POLLHUP | POLLERR | POLLNVAL)) break;
            fds[1].fd = watch->rearm;
        }
    }
    return NULL;
}

void popup_watch(RuneLinuxPopupGroup *group, int fd) {
    if (group->watch || fd < 0) return;
    struct PopupWatch *watch = calloc(1, sizeof *watch);
    if (!watch) return;
    watch->id = group->id;
    watch->wake = group->wake;
    watch->fd = fd;
    watch->rearm = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    watch->stop = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    if (watch->rearm < 0 || watch->stop < 0 || pthread_create(&watch->thread, NULL, watch_ready, watch)) {
        if (watch->rearm >= 0) close(watch->rearm);
        if (watch->stop >= 0) close(watch->stop);
        free(watch);
        return;
    }
    group->watch = watch;
}

void popup_unwatch(RuneLinuxPopupGroup *group) {
    struct PopupWatch *watch = group->watch;
    if (!watch) return;
    group->watch = NULL;
    while (eventfd_write(watch->stop, 1) < 0 && errno == EINTR) {}
    pthread_join(watch->thread, NULL);
    close(watch->stop);
    close(watch->rearm);
    free(watch);
}

bool popup_info(RuneLinuxPopupGroup *group, SDL_SysWMinfo *info) {
    SDL_VERSION(&info->version);
    return group->window && SDL_GetWindowWMInfo(group->window, info);
}

RuneLinuxPopupGroup *rune_linux_popups_connect(RuneLinuxWindow *host) {
    if (!host) return NULL;
    RuneLinuxPopupGroup *group = calloc(1, sizeof *group);
    if (!group) return NULL;
    group->id = rune_linux_id(host);
    group->window = SDL_GetWindowFromID(group->id);
    group->wake = rune_linux_wake_type(host);
    SDL_SysWMinfo info;
    if (popup_info(group, &info)) {
        switch (info.subsystem) {
        case SDL_SYSWM_X11:
            if (popup_x11_connect(group, &info)) return group;
            break;
        case SDL_SYSWM_WAYLAND:
            group->wayland = true;
            if (popup_wl_connect(group, &info)) {
                SDL_SetWindowData(group->window, RUNE_WAYLAND_INPUT_GROUP, group);
                return group;
            }
            break;
        default: break;
        }
    }
    rune_linux_popups_disconnect(group);
    return NULL;
}

void rune_linux_popups_disconnect(RuneLinuxPopupGroup *group) {
    if (!group) return;
    if (group->wayland && group->window && SDL_GetWindowFromID(group->id) == group->window &&
        SDL_GetWindowData(group->window, RUNE_WAYLAND_INPUT_GROUP) == group)
        SDL_SetWindowData(group->window, RUNE_WAYLAND_INPUT_GROUP, NULL);
    rune_linux_popups_serial_observer(group, NULL, NULL);
    group->disconnected = true;
    group->window = NULL;
    if (group->first) return; // A callback may close the parent during submission.
    if (group->wayland) popup_wl_disconnect(group);
    else popup_x11_disconnect(group);
    free(group);
}

bool rune_linux_popups_wayland(const RuneLinuxPopupGroup *group) {
    return group && group->wayland;
}

void rune_linux_popups_pump(RuneLinuxPopupGroup *group) {
    if (!group || group->disconnected) return;
    if (group->wayland) popup_wl_pump(group);
    else popup_x11_pump(group);
    if (group->watch) (void)eventfd_write(group->watch->rearm, 1);
}

bool rune_linux_popups_latest(RuneLinuxPopupGroup *group, RuneLinuxPopupInput *out) {
    if (!group || group->disconnected || !out) return false;
    if (group->wayland) return popup_wl_latest(group, out);
    if (!group->latest.generation) return false;
    *out = group->latest;
    return true;
}

bool rune_linux_popups_keyboard(const RuneLinuxPopupGroup *group) {
    return group && (group->wayland ? popup_wl_keyboard(group) : popup_x11_keyboard(group));
}

bool rune_linux_popup_origin(RuneLinuxPopupGroup *group, RuneLinuxPopup *parent,
                             int32_t *x, int32_t *y, float *scale) {
    if (!group || !group->window || (parent && parent->group != group)) return false;
    int width, pixels;
    SDL_GetWindowSize(group->window, &width, NULL);
    SDL_GL_GetDrawableSize(group->window, &pixels, NULL);
    *scale = parent ? parent->configuration.scale : (width > 0 && pixels > 0 ? (float)pixels / width : 1);
    *x = *y = 0;
    return group->wayland || popup_x11_origin(group, parent, x, y);
}

static int32_t upper_bound(int origin, int extent) {
    return origin > INT32_MAX - extent ? INT32_MAX : origin + extent;
}

bool rune_linux_popup_work_area(int32_t x, int32_t y, RuneLinuxPopupWorkArea *out) {
    // SDL indices include monitors with negative global origins. Prefer the
    // nearest monitor when the anchor falls into a gap in the virtual desktop.
    int index = -1;
    double best = 0;
    SDL_Rect bounds;
    for (int i = 0, n = SDL_GetNumVideoDisplays(); i < n; ++i) {
        SDL_Rect b;
        if (SDL_GetDisplayBounds(i, &b) < 0 || b.w <= 0 || b.h <= 0) continue;
        double dx = fmax(0, fmax((double)b.x - x, (double)x - b.x - b.w + 1));
        double dy = fmax(0, fmax((double)b.y - y, (double)y - b.y - b.h + 1));
        double distance = dx * dx + dy * dy;
        if (index < 0 || distance < best) { index = i; bounds = b; best = distance; }
        if (!distance) break;
    }
    if (index < 0) return false;
    SDL_Rect work;
    if (SDL_GetDisplayUsableBounds(index, &work) < 0 || work.w <= 0 || work.h <= 0) work = bounds;
    *out = (RuneLinuxPopupWorkArea){ work.x, work.y, upper_bound(work.x, work.w), upper_bound(work.y, work.h) };
    return true;
}

// Wayland delivers motion and modifiers in bursts before the UI thread
// drains its queue. A release or leave must still displace a noisy frame.
enum PopupPriority { PopupNoisy, PopupPress, PopupCritical };

static enum PopupPriority popup_priority(const RuneLinuxEvent *event) {
    switch (event->kind) {
        case RuneLinuxMotion: case RuneLinuxWheel: case RuneLinuxExposed: case RuneLinuxTouchMove:
            return PopupNoisy;
        case RuneLinuxFocus: return event->active ? PopupPress : PopupCritical;
        case RuneLinuxButton: return event->active && event->code ? PopupPress : PopupCritical;
        case RuneLinuxKey:
            return !event->active || (!event->repeated && event->scan == SDL_SCANCODE_ESCAPE)
                ? PopupCritical : PopupPress;
        case RuneLinuxEnter: case RuneLinuxText: case RuneLinuxTouchDown: return PopupPress;
        default: return PopupCritical;
    }
}

static bool make_popup_space(RuneLinuxPopup *popup, enum PopupPriority incoming) {
    unsigned press = POPUP_QUEUE_CAPACITY, index = 0;
    for (; index < popup->count; ++index) {
        unsigned slot = (popup->head + index) % POPUP_QUEUE_CAPACITY;
        enum PopupPriority kind = popup_priority(&popup->queue[slot]);
        if (kind == PopupNoisy) break;
        if (kind == PopupPress && press == POPUP_QUEUE_CAPACITY) press = index;
    }
    if (index == popup->count) {
        if (incoming >= PopupPress && press != POPUP_QUEUE_CAPACITY) index = press;
        else if (incoming == PopupCritical) index = 0;
        else return false;
    }
    SDL_free(popup->queue[(popup->head + index) % POPUP_QUEUE_CAPACITY].text);
    // Shift the prefix into the hole. A common front eviction stays O(1).
    for (; index; --index) {
        unsigned slot = (popup->head + index) % POPUP_QUEUE_CAPACITY;
        popup->queue[slot] = popup->queue[(slot + POPUP_QUEUE_CAPACITY - 1) % POPUP_QUEUE_CAPACITY];
    }
    popup->head = (popup->head + 1) % POPUP_QUEUE_CAPACITY;
    popup->count--;
    return true;
}

void popup_enqueue(RuneLinuxPopup *popup, RuneLinuxEvent event) {
    if (!popup || popup->done || popup->failed || (popup->passive && event.kind != RuneLinuxExposed)) {
        SDL_free(event.text);
        return;
    }
    if (popup->count) {
        unsigned tail = (popup->head + popup->count - 1) % POPUP_QUEUE_CAPACITY;
        RuneLinuxEvent *last = &popup->queue[tail];
        if (last->kind == event.kind && (event.kind == RuneLinuxMotion || event.kind == RuneLinuxExposed)) {
            *last = event;
            return;
        }
    }
    if (popup->count == POPUP_QUEUE_CAPACITY &&
        (!popup->group->wayland || !make_popup_space(popup, popup_priority(&event)))) {
        if (!popup->group->wayland) popup->failed = true;
        SDL_free(event.text);
        return;
    }
    popup->queue[(popup->head + popup->count++) % POPUP_QUEUE_CAPACITY] = event;
}

void popup_text(RuneLinuxPopup *popup, const char *text, unsigned modifiers, bool repeat) {
    if (!text || (unsigned char)text[0] < 0x20 || text[0] == 0x7f) return;
    if ((modifiers & (RuneLinuxControl | RuneLinuxSuper)) && !(modifiers & RuneLinuxAltGr)) return;
    popup_enqueue(popup, (RuneLinuxEvent){ .kind = RuneLinuxText, .text = SDL_strdup(text),
                                            .modifiers = modifiers, .repeated = repeat });
}

void popup_key(RuneLinuxPopup *popup, uint32_t symbol, uint32_t hardware,
               unsigned modifiers, bool pressed, bool repeat) {
    SDL_Scancode scan = rune_evdev_scancode(hardware);
    uint32_t cp = xkb_keysym_to_utf32(xkb_keysym_to_lower(symbol));
    SDL_Keycode code = cp >= 0x20 && cp != 0x7f ? (SDL_Keycode)cp : SDL_GetKeyFromScancode(scan);
    popup_enqueue(popup, (RuneLinuxEvent){ .kind = RuneLinuxKey, .code = code, .scan = scan,
                                           .modifiers = modifiers, .active = pressed, .repeated = repeat });
}

bool rune_linux_popup_next(RuneLinuxPopup *popup, RuneLinuxEvent *event) {
    if (!popup || !popup->count) return false;
    *event = popup->queue[popup->head];
    popup->head = (popup->head + 1) % POPUP_QUEUE_CAPACITY;
    popup->count--;
    return true;
}

bool popup_egl(RuneLinuxPopupGroup *group, EGLenum platform, void *connection) {
    if (group->display) return true;
    PFNEGLGETPLATFORMDISPLAYEXTPROC get =
        (PFNEGLGETPLATFORMDISPLAYEXTPROC)eglGetProcAddress("eglGetPlatformDisplayEXT");
    EGLDisplay display = get ? get(platform, connection, NULL) : eglGetDisplay((EGLNativeDisplayType)connection);
    if (!display || !eglInitialize(display, NULL, NULL)) return false;
    if (group->wayland) rune_linux_video_egl(display);
    EGLint attrs[] = { EGL_SURFACE_TYPE, EGL_WINDOW_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT,
                       EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE };
    EGLint count;
    if (!eglChooseConfig(display, attrs, &group->config, 1, &count) || !count) {
        if (!group->wayland) eglTerminate(display);
        return false;
    }
    group->display = display;
    return true;
}

bool popup_drawable(RuneLinuxPopup *popup, EGLNativeWindowType native) {
    EGLDisplay display = popup->group->display;
    EGLConfig config = popup->group->config;
    EGLenum api = eglQueryAPI();
    if (!eglBindAPI(EGL_OPENGL_API)) return false;
    EGLint attrs[] = { EGL_CONTEXT_MAJOR_VERSION_KHR, 3, EGL_CONTEXT_MINOR_VERSION_KHR, 3,
                       EGL_CONTEXT_OPENGL_PROFILE_MASK_KHR, EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT_KHR, EGL_NONE };
    popup->context = eglCreateContext(display, config, EGL_NO_CONTEXT, attrs);
    if (popup->context) popup->surface = eglCreateWindowSurface(display, config, native, NULL);
    eglBindAPI(api);
    return popup->context && popup->surface;
}

void popup_release_drawable(RuneLinuxPopup *popup) {
    EGLDisplay display = popup->group->display;
    if (popup->surface) eglDestroySurface(display, popup->surface);
    if (popup->context) eglDestroyContext(display, popup->context);
    popup->surface = EGL_NO_SURFACE;
    popup->context = EGL_NO_CONTEXT;
}

RuneLinuxPopup *rune_linux_popup_create(RuneLinuxPopupGroup *group, RuneLinuxPopup *parent,
                                         const RuneLinuxPopupPlacement *placement, bool passive,
                                         const RuneLinuxPopupInput *grab, RuneLinuxPopupResult *result) {
    *result = RunePopupNoParent;
    if (!group || group->disconnected || (parent && (parent->group != group || !parent->mapped || parent->done)))
        return NULL;
    if (grab && group->first != parent) { *result = RunePopupNotTopmost; return NULL; }
    if (!placement || placement->width <= 0 || placement->height <= 0 ||
        !(placement->scale > 0) || !isfinite(placement->scale)) {
        *result = RunePopupBadGeometry;
        return NULL;
    }
    RuneLinuxPopup *popup = calloc(1, sizeof *popup);
    if (!popup) { *result = RunePopupBackendFailed; return NULL; }
    popup->group = group;
    popup->parent = parent;
    popup->passive = passive;
    popup->next = group->first;
    group->first = popup;
    if (group->wayland) *result = popup_wl_open(popup, placement, grab);
    else *result = popup_x11_open(popup, placement, grab != NULL);
    if (*result == RunePopupOK) return popup;
    rune_linux_popup_close(popup);
    return NULL;
}

RuneLinuxPopupResult rune_linux_popup_reposition(RuneLinuxPopup *popup,
                                                 const RuneLinuxPopupPlacement *placement, uint32_t token) {
    if (!popup || popup->done || popup->failed || !popup->mapped) return RunePopupNoParent;
    if (!placement || placement->width <= 0 || placement->height <= 0) return RunePopupBadGeometry;
    return popup->group->wayland ? popup_wl_move(popup, placement, token)
                                 : popup_x11_move(popup, placement, token);
}

bool rune_linux_popup_configuration(RuneLinuxPopup *popup, RuneLinuxPopupConfiguration *out) {
    if (!popup || !popup->configured) return false;
    popup->configured = false;
    *out = popup->configuration;
    return true;
}

bool rune_linux_popup_bound(RuneLinuxPopup *popup, RuneLinuxPopupBinding *previous) {
    if (!popup || !popup->surface) return false;
    *previous = (RuneLinuxPopupBinding){
        .sdlWindow = SDL_GL_GetCurrentWindow(), .sdlContext = SDL_GL_GetCurrentContext(),
        .display = eglGetCurrentDisplay(), .context = eglGetCurrentContext(), .api = eglQueryAPI(),
        .draw = eglGetCurrentSurface(EGL_DRAW), .read = eglGetCurrentSurface(EGL_READ)
    };
    if (previous->sdlContext && SDL_GL_MakeCurrent(NULL, NULL) < 0) return false;
    if (!eglBindAPI(EGL_OPENGL_API) ||
        !eglMakeCurrent(popup->group->display, popup->surface, popup->surface, popup->context)) {
        rune_linux_popup_restore(*previous);
        return false;
    }
    eglSwapInterval(popup->group->display, 0);
    return true;
}

void rune_linux_popup_restore(RuneLinuxPopupBinding previous) {
    EGLDisplay current = eglGetCurrentDisplay();
    if (current) eglMakeCurrent(current, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglBindAPI(previous.api);
    if (previous.sdlContext) SDL_GL_MakeCurrent(previous.sdlWindow, previous.sdlContext);
    else if (previous.context) eglMakeCurrent(previous.display, previous.draw, previous.read, previous.context);
}

void *rune_linux_popup_gl_proc(const char *name) {
    return (void *)eglGetProcAddress(name);
}

bool rune_linux_popup_present(RuneLinuxPopup *popup) {
    if (!popup || popup->done || popup->failed || popup->group->disconnected) return false;
    if (popup->group->wayland && !popup_wl_frame(popup)) return false;
    if (!eglSwapBuffers(popup->group->display, popup->surface)) {
        if (popup->group->wayland) popup_wl_cancel_frame(popup);
        return false;
    }
    if (!popup->group->wayland && !popup->mapped && !popup_x11_map(popup)) return false;
    popup->mapped = true;
    return true;
}

bool rune_linux_popup_waiting(const RuneLinuxPopup *popup) { return popup && popup->waiting; }
bool rune_linux_popup_dismissed(const RuneLinuxPopup *popup) { return !popup || popup->done; }
bool rune_linux_popup_failed(const RuneLinuxPopup *popup) { return !popup || popup->failed; }
bool rune_linux_popup_grabbed(const RuneLinuxPopup *popup) { return popup && popup->grabbed; }

void rune_linux_popup_close(RuneLinuxPopup *popup) {
    if (!popup) return;
    RuneLinuxPopupGroup *group = popup->group;
    if (group) {
        RuneLinuxPopup **link = &group->first;
        while (*link && *link != popup) {
            RuneLinuxPopup *child = *link;
            RuneLinuxPopup *ancestor = group->wayland ? child->parent : NULL;
            while (ancestor && ancestor != popup) ancestor = ancestor->parent;
            if (ancestor) {
                // The compositor requires child roles to die before their
                // parents. Retain the detached C handle for its Swift owner.
                *link = child->next;
                child->done = true;
                child->configured = child->mapped = false;
                popup_release_drawable(child);
                popup_wl_close(child);
                child->parent = child->next = NULL;
                child->group = NULL;
            } else link = &child->next;
        }
        if (*link) *link = popup->next;
        if (!group->first) popup_unwatch(group);
        popup_release_drawable(popup);
        if (group->wayland) popup_wl_close(popup);
        else popup_x11_close(popup);
    }
    RuneLinuxEvent event;
    while (rune_linux_popup_next(popup, &event)) SDL_free(event.text);
    free(popup);
    if (group && group->disconnected && !group->first) rune_linux_popups_disconnect(group);
}
#endif

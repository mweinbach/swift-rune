#if defined(__linux__) && !defined(__ANDROID__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "RuneLinuxWayland.h"
#include "LinuxCPUFrames.h"
#include <SDL2/SDL_syswm.h>
#include <X11/Xutil.h>
#include "X11CPUUpload.h"
#include <wayland-client.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

// A Swift CpuBootTarget owns the latest complete BGRA frame. Wayland
// needs immutable copies until wl_buffer.release, so track the damage
// each busy slot missed. X11 handles its own upload lifetime.
enum { slots = 3, max_missed = 32, max_bytes = 256 * 1024 * 1024 };

typedef struct {
    struct wl_buffer *buffer;
    bool busy;
    int missed_count; // -1 requests a complete copy
    uint32_t missed[max_missed][4];
} Buffer;

typedef struct {
    struct wl_display *display;
    uint64_t display_generation;
    struct wl_event_queue *queue;
    struct wl_shm *shm;
    struct wl_shm_pool *pool;
    int32_t width, height;
    uint32_t format;
    uint8_t *bytes;
    size_t length;
    Buffer buffers[slots];
    int latest;
    struct wl_callback *next_frame;
    uint32_t window_id, wake_type;
    bool ready;
} WaylandFrames;

SDL_Window *rune_cpu_create_window(const char *title, int width, int height, Uint32 flags) {
    SDL_Window *window = NULL;
#if defined(SDL_VIDEO_DRIVER_X11) && defined(SDL_HINT_VIDEO_X11_WINDOW_VISUALID) && SDL_VERSION_ATLEAST(2, 24, 0)
    // Preserve Swift Rune's runtime transparency switch without allocating
    // a GL context or replacing the native XID during handover.
    if (!SDL_strcmp(SDL_GetCurrentVideoDriver(), "x11") && !SDL_GetHint(SDL_HINT_VIDEO_X11_WINDOW_VISUALID)) {
        Display *probe = XOpenDisplay(NULL);
        if (probe) {
            XVisualInfo visual;
            if (XMatchVisualInfo(probe, DefaultScreen(probe), 32, TrueColor, &visual)) {
                char hint[32];
                SDL_snprintf(hint, sizeof hint, "%lu", visual.visualid);
                if (SDL_SetHint(SDL_HINT_VIDEO_X11_WINDOW_VISUALID, hint)) {
                    window = SDL_CreateWindow(title, SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED, width, height, flags);
                    SDL_ResetHint(SDL_HINT_VIDEO_X11_WINDOW_VISUALID);
                }
            }
            XCloseDisplay(probe);
        }
    }
#endif
    return window ? window : SDL_CreateWindow(title, SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED, width, height, flags);
}

static bool x11_open(RuneLinuxCPUFrames *frames) {
    Display *d = frames->display;
    Window window = (Window)frames->native;
    XWindowAttributes attrs;
    frames->buffers = rune_x11_upload_create(d, window, &attrs);
    if (!frames->buffers) return false;
    frames->screen = XScreenNumberOfScreen(attrs.screen);
    frames->has_alpha = attrs.depth == 32;
    return true;
}

static void global(void *data, struct wl_registry *registry, uint32_t id, const char *name, uint32_t version) {
    RuneLinuxCPUFrames *frames = data;
    WaylandFrames *w = frames->buffers;
    if (!strcmp(name, wl_shm_interface.name) && version >= 1 && !w->shm)
        w->shm = wl_registry_bind(registry, id, &wl_shm_interface, 1);
    if (!strcmp(name, "wp_linux_drm_syncobj_manager_v1")) frames->explicit_sync = true;
}

static void global_removed(void *data, struct wl_registry *registry, uint32_t id) {
    (void)data; (void)registry; (void)id;
}

static void released(void *data, struct wl_buffer *buffer) {
    (void)buffer;
    ((Buffer *)data)->busy = false;
}

static const struct wl_registry_listener registry_events = { global, global_removed };
static const struct wl_buffer_listener buffer_events = { released };

static bool wayland_open(RuneLinuxCPUFrames *frames) {
    WaylandFrames *w = calloc(1, sizeof *w);
    if (!w) return false;
    frames->buffers = w;
    w->display = frames->display;
    w->display_generation = rune_linux_wayland_bind_display(w->display);
    if (!w->display_generation) return false;
    frames->has_alpha = true;
    w->latest = -1;
    // Never dispatch SDL input or shell callbacks during a buffer query.
    w->queue = wl_display_create_queue(frames->display);
    if (!w->queue) return false;
    struct wl_display *wrapper = wl_proxy_create_wrapper(frames->display);
    if (!wrapper) return false;
    wl_proxy_set_queue((struct wl_proxy *)wrapper, w->queue);
    struct wl_registry *registry = wl_display_get_registry(wrapper);
    wl_proxy_wrapper_destroy(wrapper);
    if (!registry) return false;
    bool ok = wl_registry_add_listener(registry, &registry_events, frames) == 0
           && wl_display_roundtrip_queue(frames->display, w->queue) >= 0 && w->shm;
    wl_registry_destroy(registry);
    return ok;
}

static bool frames_live(const WaylandFrames *w) {
    return w && rune_linux_wayland_display_matches(w->display, w->display_generation);
}

static void free_pool(WaylandFrames *w) {
    const bool alive = frames_live(w);
    for (int i = 0; i < slots; ++i) {
        Buffer *b = &w->buffers[i];
        if (alive && b->buffer) wl_buffer_destroy(b->buffer);
        *b = (Buffer){ .missed_count = -1 };
    }
    if (alive && w->pool) wl_shm_pool_destroy(w->pool);
    if (w->bytes) munmap(w->bytes, w->length);
    w->pool = NULL;
    w->bytes = NULL;
    w->latest = -1;
}

static bool ensure_pool(WaylandFrames *w, int32_t width, int32_t height, uint32_t format) {
    if (w->pool && w->width == width && w->height == height && w->format == format) return true;
    free_pool(w);
    size_t length = (size_t)width * height * 4 * slots;
    int fd = memfd_create("rune-cpu-frame", MFD_CLOEXEC | MFD_ALLOW_SEALING);
    if (fd < 0) return false;
    if (ftruncate(fd, (off_t)length) < 0) { close(fd); return false; }
    (void)fcntl(fd, F_ADD_SEALS, F_SEAL_GROW | F_SEAL_SHRINK | F_SEAL_SEAL);
    void *mapping = mmap(NULL, length, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (mapping == MAP_FAILED) { close(fd); return false; }
    w->pool = wl_shm_create_pool(w->shm, fd, (int32_t)length);
    close(fd);
    if (!w->pool) { munmap(mapping, length); return false; }
    w->bytes = mapping;
    w->length = length;
    w->width = width;
    w->height = height;
    w->format = format;
    return true;
}

static void copy_rect(uint8_t *dst, int dst_stride, const uint8_t *src, int src_stride, const uint32_t *r) {
    size_t bytes = (size_t)(r[2] - r[0]) * 4;
    for (uint32_t y = r[1]; y < r[3]; ++y) {
        size_t x = (size_t)r[0] * 4;
        memcpy(dst + y * (size_t)dst_stride + x, src + y * (size_t)src_stride + x, bytes);
    }
}

static int32_t wayland_put(RuneLinuxCPUFrames *frames, const uint8_t *pixels, int32_t width, int32_t height,
                           int32_t stride, const uint32_t *rects, uint32_t count, bool opaque) {
    WaylandFrames *w = frames->buffers;
    struct wl_surface *surface = (struct wl_surface *)frames->native;
    uint32_t format = opaque ? WL_SHM_FORMAT_XRGB8888 : WL_SHM_FORMAT_ARGB8888;
    if (!frames_live(w) || wl_display_dispatch_queue_pending(frames->display, w->queue) < 0 ||
        !ensure_pool(w, width, height, format)) return -1;

    int at = w->latest;
    if (at < 0 || w->buffers[at].busy) {
        for (at = 0; at < slots; ++at) if (!w->buffers[at].busy) break;
        if (at == slots) return 0;
    }
    Buffer *b = &w->buffers[at];
    int offset = at * width * height * 4;
    if (!b->buffer) {
        b->buffer = wl_shm_pool_create_buffer(w->pool, offset, width, height, width * 4, format);
        if (!b->buffer) return -1;
        if (wl_buffer_add_listener(b->buffer, &buffer_events, b) < 0) {
            wl_buffer_destroy(b->buffer);
            b->buffer = NULL;
            return -1;
        }
    }
    uint32_t whole[] = {0, 0, (uint32_t)width, (uint32_t)height};
    if (w->latest < 0) { rects = whole; count = 1; }
    uint8_t *destination = w->bytes + offset;
    if (b->missed_count < 0) {
        copy_rect(destination, width * 4, pixels, stride, whole);
    } else {
        for (int i = 0; i < b->missed_count; ++i)
            copy_rect(destination, width * 4, pixels, stride, b->missed[i]);
        for (uint32_t i = 0; i < count; ++i)
            copy_rect(destination, width * 4, pixels, stride, rects + i * 4);
    }
    wl_surface_attach(surface, b->buffer, 0, 0);
    if (wl_surface_get_version(surface) >= WL_SURFACE_DAMAGE_BUFFER_SINCE_VERSION) {
        for (uint32_t i = 0; i < count; ++i) {
            const uint32_t *r = rects + i * 4;
            wl_surface_damage_buffer(surface, r[0], r[1], r[2] - r[0], r[3] - r[1]);
        }
    } else {
        wl_surface_damage(surface, 0, 0, INT32_MAX, INT32_MAX);
    }
    wl_surface_commit(surface);
    b->busy = true;
    b->missed_count = 0;
    w->latest = at;
    for (int i = 0; i < slots; ++i) {
        Buffer *other = &w->buffers[i];
        if (i == at || other->missed_count < 0) continue;
        if ((uint32_t)other->missed_count + count > max_missed) {
            other->missed_count = -1;
        } else {
            memcpy(other->missed + other->missed_count, rects, count * sizeof(other->missed[0]));
            other->missed_count += (int)count;
        }
    }
    return wl_display_flush(frames->display) >= 0 || errno == EAGAIN ? 1 : -1;
}

RuneLinuxCPUFrames *rune_cpu_frames_create(SDL_Window *window) {
    SDL_SysWMinfo info = {0};
    SDL_VERSION(&info.version);
    if (!SDL_GetWindowWMInfo(window, &info)) return NULL;
    RuneLinuxCPUFrames *frames = calloc(1, sizeof *frames);
    if (!frames) return NULL;
#ifdef SDL_VIDEO_DRIVER_X11
    if (info.subsystem == SDL_SYSWM_X11) {
        frames->kind = RuneEmbedXlib;
        frames->display = info.info.x11.display;
        frames->native = info.info.x11.window;
        if (frames->display && frames->native && x11_open(frames)) return frames;
    }
#endif
#ifdef SDL_VIDEO_DRIVER_WAYLAND
    if (info.subsystem == SDL_SYSWM_WAYLAND) {
        frames->kind = RuneEmbedWayland;
        frames->display = info.info.wl.display;
        frames->native = (uintptr_t)info.info.wl.surface;
        if (frames->display && frames->native && wayland_open(frames)) return frames;
    }
#endif
    rune_cpu_frames_destroy(frames);
    return NULL;
}

static WaylandFrames *cpu_wayland(RuneLinuxWindow *host) {
    RuneLinuxCPUFrames *frames = host ? rune_linux_cpu_frames(host) : NULL;
    if (!frames || frames->retired || frames->kind != RuneEmbedWayland) return NULL;
    return frames_live(frames->buffers) ? frames->buffers : NULL;
}

static void frame_ready(void *data, struct wl_callback *callback, uint32_t time) {
    (void)time;
    WaylandFrames *w = data;
    w->next_frame = NULL;
    wl_callback_destroy(callback);
    w->ready = true;
    rune_linux_wake(w->window_id, w->wake_type);
}

bool rune_linux_cpu_request_frame(RuneLinuxWindow *host) {
    WaylandFrames *w = cpu_wayland(host);
    if (!w) return false;
    if (w->next_frame) return true;
    // Inherit the SDL surface's event queue so the callback wakes SDL_WaitEvent.
    // Buffer releases use our private queue and never dispatch application input.
    struct wl_surface *surface = (struct wl_surface *)rune_linux_cpu_frames(host)->native;
    static const struct wl_callback_listener listener = { .done = frame_ready };
    struct wl_callback *callback = wl_surface_frame(surface);
    if (!callback) return false;
    if (wl_callback_add_listener(callback, &listener, w) < 0) {
        wl_callback_destroy(callback);
        return false;
    }
    w->window_id = rune_linux_id(host);
    w->wake_type = rune_linux_wake_type(host);
    w->next_frame = callback;
    return true;
}

bool rune_linux_cpu_frame_pending(RuneLinuxWindow *host) {
    WaylandFrames *w = cpu_wayland(host);
    return w && w->next_frame;
}

bool rune_linux_cpu_take_frame_wake(RuneLinuxWindow *host) {
    WaylandFrames *w = cpu_wayland(host);
    if (!w || !w->ready) return false;
    w->ready = false;
    return true;
}

bool rune_linux_cpu_repaint_owed(RuneLinuxWindow *host, bool wait) {
    RuneLinuxCPUFrames *frames = host ? rune_linux_cpu_frames(host) : NULL;
    return frames && !frames->retired && frames->kind == RuneEmbedXlib &&
        rune_x11_upload_owed(frames->buffers, wait);
}

// Test before asking Wayland for presentation feedback. If no slot is
// available the host retries later, without arming feedback on a frame
// that cannot be committed. Release events only make more slots available.
bool rune_linux_cpu_available(RuneLinuxWindow *host, int32_t width, int32_t height, bool opaque) {
    RuneLinuxCPUFrames *frames = rune_linux_cpu_frames(host);
    if (!frames || frames->retired) return false;
    if (frames->kind != RuneEmbedWayland) return true;
    WaylandFrames *w = frames->buffers;
    uint32_t format = opaque ? WL_SHM_FORMAT_XRGB8888 : WL_SHM_FORMAT_ARGB8888;
    if (!frames_live(w)) return false;
    if (w->width != width || w->height != height || w->format != format) return true;
    if (wl_display_dispatch_queue_pending(frames->display, w->queue) < 0) return true;
    for (int i = 0; i < slots; ++i) if (!w->buffers[i].busy) return true;
    return false;
}

int32_t rune_cpu_frames_present(RuneLinuxCPUFrames *frames, const uint8_t *pixels, int32_t width, int32_t height,
                                int32_t stride, const uint32_t *rects, uint32_t count, bool opaque) {
    if (!frames || frames->retired || !pixels || !rects || !count || count > max_bytes / 16 ||
        (frames->kind == RuneEmbedWayland && count > max_missed) ||
        width <= 0 || height <= 0 || width > max_bytes / 4 || stride < width * 4 || height > max_bytes / stride)
        return -1;
    for (uint32_t i = 0; i < count; ++i) {
        const uint32_t *r = rects + i * 4;
        if (r[2] <= r[0] || r[3] <= r[1] || r[2] > (uint32_t)width || r[3] > (uint32_t)height) return -1;
    }
    return frames->kind == RuneEmbedXlib
        ? rune_x11_upload_present(frames->buffers, pixels, width, height, stride, rects, count)
        : wayland_put(frames, pixels, width, height, stride, rects, count, opaque);
}

void rune_cpu_frames_trim(RuneLinuxCPUFrames *frames) {
    if (!frames || !frames->buffers) return;
    if (frames->kind == RuneEmbedXlib) {
        rune_x11_upload_trim(frames->buffers, frames->retired);
    } else if (frames->kind == RuneEmbedWayland) {
        WaylandFrames *w = frames->buffers;
        if (frames->retired) {
            if (w->next_frame && frames_live(w)) wl_callback_destroy(w->next_frame);
            w->next_frame = NULL;
            w->ready = false;
        }
        free_pool(w);
    }
}

void rune_cpu_frames_destroy(RuneLinuxCPUFrames *frames) {
    if (!frames) return;
    if (frames->gpu) rune_linux_gpu_release(frames->gpu);
    if (frames->buffers) {
        if (frames->kind == RuneEmbedXlib) {
            rune_x11_upload_destroy(frames->buffers);
        } else {
            WaylandFrames *w = frames->buffers;
            if (w->next_frame && frames_live(w)) wl_callback_destroy(w->next_frame);
            free_pool(w);
            if (frames_live(w)) {
                if (w->shm) wl_shm_destroy(w->shm);
                if (w->queue) wl_event_queue_destroy(w->queue);
            }
            free(w);
        }
    }
    free(frames);
}
#endif

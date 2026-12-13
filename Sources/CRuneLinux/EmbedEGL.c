#if defined(__linux__) && !defined(__ANDROID__)
#include "../CRuneGL/embed_egl.inc"
#include "LinuxCPUFrames.h"
#include "LinuxVideoSession.h"
#include <wayland-client.h>
#include <strings.h>

// Window startup shares the embedder's EGL device/surface machinery, with
// a desktop GL 3.3 context matching the existing SDL and popup renderers.
// The worker never creates a swap chain. This lets Wayland keep displaying
// wl_shm frames during adapter discovery and program compilation.
struct RuneLinuxGPUPreparation {
    RuneGLEmbedDevice *device;
    RuneGLEmbedSurface warm;
    RuneGLEmbedSurface *attached;
    bool software;
    int width, height;
};

static _Thread_local RuneLinuxGPUPreparation *drawing;

void *rune_linux_gpu_proc(const char *name) { return rune_gl_embed_proc(name); }

RuneLinuxGPUPreparation *rune_linux_prepare_gpu(RuneLinuxWindow *host, char *error, size_t capacity) {
    RuneLinuxCPUFrames *frames = rune_linux_cpu_frames(host);
    if (!frames) return NULL;
    RuneLinuxGPUPreparation *gpu = calloc(1, sizeof *gpu);
    if (!gpu) return NULL;
    RuneGLEmbedDevice *d = embed_create_device(frames->kind, frames->display, frames->screen, frames->native,
                                              EGL_OPENGL_API, rune_linux_video_egl, error, capacity);
    if (!d) { free(gpu); return NULL; }
    gpu->device = d;
    gpu->warm.device = d;
    if (rune_gl_embed_begin(&gpu->warm) != 1) {
        // EGL before KHR_surfaceless_context needs a tiny drawable.
        const EGLint attrs[] = { EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE };
        gpu->warm.surface = eglCreatePbufferSurface(d->display, d->config, attrs);
        if (!gpu->warm.surface || rune_gl_embed_begin(&gpu->warm) != 1) {
            if (error && capacity) snprintf(error, capacity, "Opening an offscreen OpenGL context failed");
            rune_linux_gpu_release(gpu);
            return NULL;
        }
    }
    typedef const char *(*GetString)(unsigned);
    GetString get = (GetString)rune_gl_embed_proc("glGetString");
    const char *renderer = get ? get(0x1F01 /* GL_RENDERER */) : NULL;
    // The worker can decide to defer software before allocating a
    // renderer. Match the same GL-only tokens as GpuFallbackChain.
    static const char *const software[] = {
        "llvmpipe", "lavapipe", "softpipe", "swrast", "swiftshader", "mesa offscreen", "software rasterizer"
    };
    for (size_t i = 0; renderer && i < sizeof software / sizeof *software && !gpu->software; ++i) {
        size_t length = strlen(software[i]);
        for (const char *at = renderer; *at; ++at) {
            if (strncasecmp(at, software[i], length) == 0) {
                gpu->software = true;
                break;
            }
        }
    }
    return gpu;
}

bool rune_linux_gpu_is_software(const RuneLinuxGPUPreparation *gpu) { return gpu && gpu->software; }

void rune_linux_gpu_warmed(RuneLinuxGPUPreparation *gpu) {
    if (!gpu) return;
    rune_gl_embed_end(&gpu->warm);
    if (gpu->warm.surface) {
        eglDestroySurface(gpu->device->display, gpu->warm.surface);
        gpu->warm.surface = EGL_NO_SURFACE;
    }
}

bool rune_cpu_gpu_current(void) {
    return drawing && eglGetCurrentContext() == drawing->device->context;
}

void rune_cpu_gpu_end(void) {
    if (!drawing) return;
    rune_gl_embed_end(drawing->attached);
    drawing = NULL;
}

void rune_linux_gpu_release(RuneLinuxGPUPreparation *gpu) {
    if (!gpu) return;
    if (drawing == gpu) rune_cpu_gpu_end();
    rune_linux_gpu_warmed(gpu);
    rune_gl_embed_detach(gpu->attached);
    rune_gl_embed_device_release(gpu->device);
    free(gpu);
}

bool rune_cpu_gpu_begin(RuneLinuxCPUFrames *frames, int width, int height) {
    RuneLinuxGPUPreparation *gpu = frames->gpu;
    if (!gpu || !gpu->attached || rune_gl_embed_device_lost(gpu->device)) return false;
    if (width > 0 && height > 0 && (width != gpu->width || height != gpu->height)) {
        rune_gl_embed_resize(gpu->attached, width, height);
        gpu->width = width;
        gpu->height = height;
    }
    if (drawing == gpu && rune_cpu_gpu_current()) return true;
    rune_cpu_gpu_end();
    if (SDL_GL_GetCurrentContext() && SDL_GL_MakeCurrent(NULL, NULL) < 0) return false;
    if (rune_gl_embed_begin(gpu->attached) != 1) return false;
    drawing = gpu;
    return true;
}

bool rune_cpu_gpu_swap(RuneLinuxCPUFrames *frames) {
    // Drivers may report EGL_SUCCESS on a disconnected Wayland display.
    if (frames->gpu && frames->gpu == drawing && rune_cpu_gpu_current()
        && (frames->kind != RuneEmbedWayland || !wl_display_get_error(frames->display))
        && rune_gl_embed_present(drawing->attached) == 1
        && (frames->kind != RuneEmbedWayland || !wl_display_get_error(frames->display))) return true;
    SDL_SetError("Presenting the window's EGL surface failed");
    return false;
}

bool rune_cpu_gpu_interval(RuneLinuxCPUFrames *frames, bool enabled) {
    if (!drawing || drawing != frames->gpu) return false;
    return eglSwapInterval(drawing->device->display, enabled ? 1 : 0) && enabled;
}

bool rune_linux_take_gpu(RuneLinuxWindow *host, RuneLinuxGPUPreparation *gpu, bool vsync,
                         char *error, size_t capacity) {
    RuneLinuxCPUFrames *frames = rune_linux_cpu_frames(host);
    if (!frames || !gpu || frames->gpu || gpu->warm.active) {
        rune_linux_gpu_release(gpu);
        return false;
    }
    int w, h, pw, ph;
    rune_linux_size(host, &w, &h, &pw, &ph);
    // Retire CPU submission *before* creating a driver-owned surface.
    // Explicit-sync compositors reject even one later shm attachment.
    frames->retired = true;
    if (frames->kind == RuneEmbedXlib) rune_cpu_frames_trim(frames);
    gpu->attached = rune_gl_embed_attach(gpu->device, frames->native, pw, ph, error, capacity);
    if (!gpu->attached) {
        rune_linux_gpu_release(gpu);
        return false;
    }
    frames->gpu = gpu;
    gpu->width = pw;
    gpu->height = ph;
    if (!rune_linux_make_current(host)) {
        if (error && capacity) snprintf(error, capacity, "Binding the prepared OpenGL window failed");
        frames->gpu = NULL;
        rune_linux_gpu_release(gpu);
        return false;
    }
    rune_linux_set_vsync(host, vsync);
    return true;
}

bool rune_linux_revive_cpu(RuneLinuxWindow *host) {
    RuneLinuxCPUFrames *frames = rune_linux_cpu_frames(host);
    if (!frames) return false;
    rune_linux_gpu_release(frames->gpu);
    frames->gpu = NULL;
    if (frames->retired && frames->explicit_sync) return false;
    frames->retired = false;
    rune_cpu_frames_trim(frames);
    return true;
}
#endif

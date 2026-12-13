#pragma once
#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneGLEmbedDevice RuneGLEmbedDevice;
typedef struct RuneGLEmbedSurface RuneGLEmbedSurface;
enum {
    RuneEmbedWin32 = 1, RuneEmbedXlib = 2, RuneEmbedXcb = 3, RuneEmbedWayland = 4, RuneEmbedAndroid = 5,
};

/// The platform host implements these entry points using EGL or WGL. All
/// handles belong to the application. Only the binding and GL context belong
/// to Rune. A device may serve multiple compatible windows on its UI thread.
RuneGLEmbedDevice *rune_gl_embed_device(int32_t kind, void *display, int32_t screen, uintptr_t window,
                                        char *error, size_t capacity);
void rune_gl_embed_device_release(RuneGLEmbedDevice *device);
int32_t rune_gl_embed_device_lost(const RuneGLEmbedDevice *device);
/// True when the selected configuration and native window both retain alpha.
int32_t rune_gl_embed_supports_alpha(const RuneGLEmbedDevice *device, uintptr_t window);
RuneGLEmbedSurface *rune_gl_embed_attach(RuneGLEmbedDevice *device, uintptr_t window,
                                        int32_t width, int32_t height, char *error, size_t capacity);
void rune_gl_embed_resize(RuneGLEmbedSurface *surface, int32_t width, int32_t height);
void rune_gl_embed_detach(RuneGLEmbedSurface *surface);
/// Begin and present return 1 on success, 0 on a retryable miss, -1 on
/// device loss. Every successful begin must be paired with exactly one end.
int32_t rune_gl_embed_begin(RuneGLEmbedSurface *surface);
int32_t rune_gl_embed_present(RuneGLEmbedSurface *surface);
void rune_gl_embed_end(RuneGLEmbedSurface *surface);
void *rune_gl_embed_proc(const char *name);
uint32_t rune_gl_embed_dimension(void);

#ifdef __cplusplus
}
#endif

#ifndef C_RUNE_GL_SURFACE_H
#define C_RUNE_GL_SURFACE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneGL RuneGL;

typedef struct RuneGLSurfaceDraw {
    uint32_t before_instance;
    uint64_t key;
    uint64_t version;
    // viewport, node, image, radii, clip bounds, fade, fade origin, color,
    // sampling, orientation, per-edge clip fades, offsets, and clip radii.
    float uniforms[13][4];
    // Linear content and target peaks, followed by their PQ encodings.
    float hdr[4];
} RuneGLSurfaceDraw;

#if defined(__linux__) && !defined(__ANDROID__)
int rune_dmabuf_copy_plane(int fd, uint32_t offset, uint32_t stride, uint32_t row,
                           uint32_t rows, uint8_t *out, size_t capacity);
#endif

#if defined(__linux__)
typedef struct RuneDmaBufPlane {
    int32_t fd;
    uint32_t offset, stride;
    uint64_t modifier;
} RuneDmaBufPlane;

typedef struct RuneGLExternalStorage RuneGLExternalStorage;

typedef struct RuneGLExternalImage {
    const RuneDmaBufPlane *planes;
    uint32_t count, fourcc;
    int32_t acquire_fd;
    void *hardware_buffer;
    uint32_t hardware_format, matrix, full_range;
    RuneGLExternalStorage *cached;
} RuneGLExternalImage;

#if defined(__ANDROID__)
typedef struct RuneHardwareBufferDesc {
    uint32_t width, height, layers, format;
    uint64_t usage;
    uint32_t stride, rfu0;
    uint64_t rfu1;
} RuneHardwareBufferDesc;
int rune_gl_hardware_buffer_ref(void *buffer, int take_ownership, RuneHardwareBufferDesc *desc);
void rune_gl_hardware_buffer_release(void *buffer);
int rune_gl_hardware_buffer_id(void *buffer, uint64_t *id);
int rune_gl_hardware_buffer_capabilities(RuneGL *renderer);
#endif

/* Open one EGL image per logical plane. GL texture siblings remain valid
 * after closing this optional cache entry. */
RuneGLExternalStorage *rune_gl_external_open(int width, int height, int format, const RuneGLExternalImage *source);
void rune_gl_external_close(RuneGLExternalStorage *storage);

/* Bind immutable producer storage on the current EGL context. On failure
 * the old surface stays intact so a deferred producer can retry later. */
int rune_gl_surface_import_external(RuneGL *r, uint64_t key, uint64_t version, int width, int height,
                                    int format, const RuneGLExternalImage *source);
/* Last-resort retirement if queue allocation or GL fence creation failed. */
void rune_gl_surface_finish_borrowed(RuneGL *r);
int rune_gl_dmabuf_render_node(char *path, size_t capacity);
int rune_gl_dmabuf_modifiers(uint32_t fourcc, uint64_t *modifiers, int capacity);
#endif

/* Direct imports for custom render passes. Each key is an immutable
 * revision. All operations use the same current GL 3.3 / GLES 3 context. */
typedef struct RuneGLPlaneContext RuneGLPlaneContext;
typedef void *(*RuneGLPlaneResolve)(const char *name);

/* Desktop GL 4.4. A slot is leased from before its first timestamp through
 * completion. Only result() may run off the rendering context, after the
 * fence following end() signals. Unsupported contexts return NULL. */
enum { RuneGLSurfaceTimingSlots = 8 };
typedef struct RuneGLSurfaceTimer RuneGLSurfaceTimer;
RuneGLSurfaceTimer *rune_gl_surface_timer_create(RuneGLPlaneResolve resolve);
void rune_gl_surface_timer_begin(RuneGLSurfaceTimer *timer, int slot);
void rune_gl_surface_timer_end(RuneGLSurfaceTimer *timer, int slot);
int rune_gl_surface_timer_result(const RuneGLSurfaceTimer *timer, int slot, uint64_t *start_ns, uint64_t *end_ns);
void rune_gl_surface_timer_destroy(RuneGLSurfaceTimer *timer, int context_lost);

RuneGLPlaneContext *rune_gl_planes_create(RuneGLPlaneResolve resolve, char *error, size_t capacity);
int rune_gl_planes_configure(RuneGLPlaneContext *ctx, int es, const char *vs, const char *fs,
                             char *error, size_t capacity);
/* blend is 0 for source-over, 1 for additive, -1 to clear by coverage. */
int rune_gl_planes_draw(RuneGLPlaneContext *ctx, float width, float height, float x, float y, int blend,
                        const RuneGLSurfaceDraw *draw, char *error, size_t capacity);
uint64_t rune_gl_planes_uniform_writes(const RuneGLPlaneContext *ctx);
void rune_gl_planes_destroy(RuneGLPlaneContext *ctx);
/* Release CPU allocations after losing the GL context. Texture handles
 * have already been retired by the driver and must not be touched. */
void rune_gl_planes_abandon(RuneGLPlaneContext *ctx);
/* A leased byte-ring slot. Each rectangle is four unsigned luma texel
 * coordinates x, y, width, height. A preceding version of zero creates a new
 * pair. Partial with count zero advances identity without touching texels. */
typedef struct RuneGLSurfaceUpdate {
    uint64_t previous;
    const uint32_t *rects;
    size_t count;
    int partial;
} RuneGLSurfaceUpdate;
int rune_gl_planes_upload_regions(RuneGLPlaneContext *ctx, uint64_t key, int width, int height,
                            int format, const uint8_t *plane0, size_t bytes0, const uint8_t *plane1,
                            size_t bytes1, RuneGLSurfaceUpdate update, char *error, size_t capacity);
/* Drop an idle slot without invalidating other placements of this surface. */
void rune_gl_surface_trim_slot(RuneGL *r, uint64_t key, uint64_t version);
int rune_gl_surface_upload_regions(RuneGL *r, uint64_t key, uint64_t version, int width, int height,
                            int format, const uint8_t *plane0, size_t bytes0, const uint8_t *plane1,
                            size_t bytes1, RuneGLSurfaceUpdate update, char *error, size_t capacity);
int rune_gl_planes_upload(RuneGLPlaneContext *ctx, uint64_t key, int width, int height, int format,
                          const uint8_t *plane0, size_t bytes0, const uint8_t *plane1, size_t bytes1,
                          char *error, size_t capacity);
#if defined(__linux__)
int rune_gl_planes_external(RuneGLPlaneContext *ctx, uint64_t key, int width, int height,
                            int format, const RuneGLExternalImage *source);
#endif
uint32_t rune_gl_planes_texture(RuneGLPlaneContext *ctx, uint64_t key, int plane);
void rune_gl_planes_drop(RuneGLPlaneContext *ctx, uint64_t key);
void *rune_gl_planes_submit(RuneGLPlaneContext *ctx);
int rune_gl_planes_poll(RuneGLPlaneContext *ctx, void *fence, int wait);

int rune_gl_configure_surfaces(RuneGL *r, const char *vertex, const char *fragment,
                               char *error, size_t capacity);
/* The caller retains the planes for this call only. A new version must be
 * supplied whenever the bytes or format of a particular key change. */
int rune_gl_surface_upload(RuneGL *r, uint64_t key, uint64_t version, int width,
                           int height, int format, const uint8_t *plane0, size_t bytes0,
                           const uint8_t *plane1, size_t bytes1, char *error, size_t capacity);
/* The callback fills an allocated RGBA8 texture on the current context.
 * Returns zero on unsupported interop so the caller can upload the original planes. */
typedef int (*RuneGLSurfaceCopy)(void *source, uint32_t texture);
int rune_gl_surface_copy_rgba(RuneGL *r, uint64_t key, uint64_t version, int width, int height,
                              RuneGLSurfaceCopy copy, void *source, char *error, size_t capacity);
/* The callback fills the luma R8 texture and half-size chroma RG8 texture together. */
typedef int (*RuneGLPlaneCopy)(void *source, uint32_t luma, uint32_t chroma);
/* One callback per import. The pair receives R8/RG8 for NV12 or
 * RG8/RGBA8 little-endian byte pairs for P010. Packed storage is RGBA8
 * or RGBA16F. The source is borrowed for the duration of the callback. */
int rune_gl_surface_copy_planes(RuneGL *r, uint64_t key, uint64_t version, int width, int height, int format,
                                RuneGLSurfaceCopy packed, RuneGLPlaneCopy pair, void *source,
                                char *error, size_t capacity);
int rune_gl_planes_copy(RuneGLPlaneContext *ctx, uint64_t key, int width, int height, int format,
                        RuneGLSurfaceCopy packed, RuneGLPlaneCopy pair, void *source,
                        char *error, size_t capacity);
int rune_gl_surface_copy_nv12(RuneGL *r, uint64_t key, uint64_t version, int width, int height,
                              int format, RuneGLPlaneCopy copy, void *source, char *error, size_t capacity);
/* Fence-based completion. A wait returns 1 for completion, 0 if polling a
 * pending fence, and -1 on an invalid/lost context. */
void *rune_gl_surface_fence(RuneGL *r);
/* Flush all preceding commands to the device before returning the fence. */
void *rune_gl_submit_fence(RuneGL *r);
int rune_gl_surface_wait(RuneGL *r, void *fence, int wait);
void rune_gl_surface_fence_free(RuneGL *r, void *fence);
int rune_gl_render_surfaces(RuneGL *r, int width, int height, const float *clear_rgba,
                            int srgb_blend, const void *instances, size_t count,
                            const uint8_t *glyphs, int glyph_width, int glyph_height,
                            const uint8_t *images, int image_width, int image_height,
                            const RuneGLSurfaceDraw *draws, size_t draw_count,
                            char *error, size_t capacity);

#ifdef __cplusplus
}
#endif
#endif

#ifndef C_RUNE_GL_H
#define C_RUNE_GL_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneGL RuneGL;

/* Optional per-frame counters. Only draw calls targeting renderer-owned
 * command streams count. Taking the result also stops the measurement. */
typedef struct {
    uint16_t draw_calls;
    uint8_t render_passes;
} RuneGLFrameDrawStats;
void rune_gl_reset_frame_draw_stats(RuneGL *renderer);
RuneGLFrameDrawStats rune_gl_take_frame_draw_stats(RuneGL *renderer);

/* Logical storage currently owned by the GL renderer, independent of the drawable. */
typedef struct { uint64_t bytes; uint32_t count; } RuneGLAllocation;
typedef struct {
    RuneGLAllocation live, retained, spare, shader, blur, damage, backdrop, pyramid;
    RuneGLAllocation glyphs, outlines, images, surfaces, instances;
} RuneGLResources;
RuneGLResources rune_gl_resources(const RuneGL *renderer);
/* The part of the backdrop and pyramid totals required for the current frame. */
RuneGLAllocation rune_gl_pinned_backdrops(const RuneGL *renderer);

typedef void *(*RuneGLResolve)(const char *name);
#include "RuneGLProgramCache.h"
#include "RuneGLImageWriter.h"

/* Captures a top-left crop of the current desktop window before it is swapped.
 * Output is top-down RGBA8. Restores the framebuffer and pixel pack state. */
int rune_gl_window_snapshot(RuneGLResolve resolve, int32_t x, int32_t y, int32_t width,
                            int32_t height, int32_t framebuffer_height, uint8_t *rgba, size_t capacity);

/* Read an R8 glyph page in atlas row order, or query its dimensions when
 * bytes is NULL. Returns 1 on success, 0 for a missing page, -1 on error. */
int rune_gl_read_glyph_page(RuneGL *renderer, RuneGLResolve resolve, size_t page, int32_t *width,
                            int32_t *height, uint8_t *bytes, size_t capacity);

/* All calls require the same current GL 3.3 core or GLES 3 context.
 * Shader sources use the RuneRef primitive ABI, without a #version directive.
 * On failure the supplied error buffer receives a NUL-terminated diagnostic. */
/* Open the shared compositor/device without a primitive pipeline. Callers
 * configure the production and/or reference pipeline before drawing that ABI. */
RuneGL *rune_gl_create_device(RuneGLResolve resolve, const char *fullscreen_source,
                              const char *layer_source, char *error, size_t error_size);
/* Optional compact fullscreen pipeline for the compositor's root presentation and clear. */
int rune_gl_configure_present(RuneGL *renderer, const char *fullscreen_source, const char *fragment_source,
                              char *error, size_t error_capacity);
int rune_gl_configure_reference_blur(RuneGL *renderer, const char *fullscreen_source, const char *fragment_source,
                                     char *error, size_t error_capacity);
int rune_gl_configure_reference(RuneGL *renderer, const char *vertex_source,
                                const char *fragment_source, char *error, size_t error_size);

/* Also compile and validate the reference pipeline during creation. */
RuneGL *rune_gl_create(RuneGLResolve resolve, const char *vertex_source,
                       const char *fragment_source, const char *fullscreen_source,
                       const char *layer_source, char *error, size_t error_size);
void rune_gl_destroy(RuneGL *renderer);
/// Multiply the current drawable's two bottom corners by a circular arc's
/// coverage. The top is joined to the client-side title bar.
int rune_gl_mask_bottom_corners(RuneGL *renderer, int width, int height, float radius,
                                int srgb_blend, char *error, size_t capacity);

/* Frees host allocations without a single GL call when the context is lost or
 * will be destroyed and cannot be made current. The context owns its GL names. */
void rune_gl_abandon(RuneGL *renderer);

/* The synchronous callback draws into an isolated framebuffer, using the
 * snapshot texture as its optional backdrop. Return 1 to composite the result,
 * 0 to fail the frame. Passing NULL unregisters the hook. */
typedef int (*RuneGLEffectHook)(void *user, size_t instance_index, uint32_t framebuffer,
                                uint32_t backdrop, int width, int height, int origin_x, int origin_y);
void rune_gl_set_effect_hook(RuneGL *renderer, RuneGLEffectHook hook, void *user);
/* The active effect's GL color attachment format. An isolated layer
 * can match the root format. Use in_layer to distinguish them. */
uint32_t rune_gl_effect_target(const RuneGL *renderer, int *in_layer);
/* Current hook's [left,top,width,height] in the active pass. */
void rune_gl_effect_scissor(const RuneGL *renderer, uint32_t out[4]);

/* Scope a host compositor that draws custom passes around the Rune UI pass. */
uint32_t rune_gl_draw_framebuffer(const RuneGL *renderer);
/* Writes to an app-owned GL buffer without disturbing Rune's bindings. */
int rune_gl_compositor_write_buffer(RuneGL *renderer, RuneGLResolve resolve, uint32_t buffer,
                                    size_t offset, const void *bytes, size_t length);
void rune_gl_bind_draw_framebuffer(RuneGL *renderer, uint32_t framebuffer);

/* Scope direct texture capture to an offscreen draw. A floating root keeps
 * extended linear values through blending. Reset with all flags zero before
 * returning the renderer to display or ordinary screenshot use. */
void rune_gl_capture_target(RuneGL *renderer, int active, int floating, int straight);
/* Seed the isolated working attachment from the caller's color attachment
 * before a scaled pass. The source and target must have the same extent. */
void rune_gl_capture_load(RuneGL *renderer, int load);

const char *rune_gl_renderer(const RuneGL *renderer);
const char *rune_gl_vendor(const RuneGL *renderer);
const char *rune_gl_version(const RuneGL *renderer);

/* Query once while the opening context is current. GL 3.3 and ES 3.0
 * deliberately never probe compute or shader-storage tokens. */
typedef struct {
    uint32_t texture_2d, texture_3d, array_layers, vertex_attributes;
    uint32_t color_attachments, sampled_textures, uniform_blocks;
    uint32_t uniform_size, uniform_alignment;
    uint32_t storage_blocks, storage_images, storage_size, storage_alignment;
    uint32_t workgroup_size, workgroup_memory;
} RuneGLDeviceLimits;
RuneGLDeviceLimits rune_gl_device_limits(const RuneGL *renderer);

/* Update an existing R8 (channels=1) or RGBA8 (channels=4) atlas. Previous
 * is the last successfully uploaded image and both buffers have exactly
 * width*height*channels bytes. Only changed texels' bounding rectangle is sent.
 * The next render reuses the texture by passing NULL in its place. */
int rune_gl_patch_atlas(RuneGL *renderer, int channels, int width, int height,
                        const uint8_t *previous, const uint8_t *next,
                        char *error, size_t error_size);

/* Each instance contains the 36 consecutive floats of RuneRef.Primitive.
 * Each atlas contains width*height tightly packed pixels (R8 or RGBA8).
 * Pass NULL for an unchanged, already uploaded atlas of the same size/format.
 * The current draw framebuffer is the destination. Returns 1 on success.
 * The renderer owns its GL draw state; the host owns presentation/swap. */
int rune_gl_render(RuneGL *renderer, int width, int height, const float *clear_rgba,
                   int srgb_blend, const void *instances, size_t count,
                   const uint8_t *glyphs, int glyph_width, int glyph_height,
                   const uint8_t *images, int image_width, int image_height,
                   char *error, size_t error_size);

#ifdef __cplusplus
}
#endif

#include "RuneGLPass.h"
#include "CRuneGLSurface.h"
#include "CRuneGLCompletion.h"
#include "RuneGLFrame.h"
#include "RuneGLLayerCache.h"
#include "RuneGLPresentDamage.h"
#include "RuneGLEmbed.h"

#endif

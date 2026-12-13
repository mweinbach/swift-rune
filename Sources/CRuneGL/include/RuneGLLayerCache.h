#ifndef RUNE_GL_LAYER_CACHE_H
#define RUNE_GL_LAYER_CACHE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneGL RuneGL;
typedef struct { uint64_t key, signature; } RuneGLCachedLayer;
/* A whole retained texture has tile_size zero. Other textures are the
 * 64-pixel buckets in one layer's stable, local coordinate grid. */
typedef struct {
    RuneGLCachedLayer id;
    uint64_t bytes;
    uint32_t tile_size, layer_width, layer_height, col, row, width, height;
} RuneGLCachedTexture;
typedef struct {
    RuneGLCachedTexture texture;
    int32_t x, y;
    uint32_t marker, end, first_run, run_count, render;
} RuneGLTileJob;
typedef struct { uint32_t first, count, left, top, width, height; } RuneGLTileRun;
typedef struct { uint64_t budget; uint32_t dimension, bytes_per_pixel; } RuneGLLayerLimits;

/* Select the working format before visiting cache markers or budgeting tiles.
 * Returns one when prior targets were retired. High depth captures override
 * SDR matching. The standalone C API retains its floating-point default. */
int rune_gl_prepare_layer_format(RuneGL *renderer, int srgb_blend, int match_surface);
RuneGLLayerLimits rune_gl_layer_limits(const RuneGL *renderer);
size_t rune_gl_layer_textures(const RuneGL *renderer, RuneGLCachedTexture *out, size_t capacity);
/* Latest Gaussian work allocation and cumulative kernel upload count.
 * The direct path owns one work texture and the reduced path owns two. */
typedef struct {
    uint32_t width, height, secondary_width, secondary_height;
    uint64_t kernel_writes;
} RuneGLLayerBlurStats;
RuneGLLayerBlurStats rune_gl_layer_blur_stats(const RuneGL *renderer);
typedef struct {
    uint64_t cache_hits, cache_misses, blur_passes, accumulation_passes;
    uint64_t cache_count, cache_bytes, scratch_bytes;
} RuneGLDropShadowStats;
RuneGLDropShadowStats rune_gl_drop_shadow_stats(const RuneGL *renderer);
/* A nonzero generation certifies unchanged geometry and planner inputs for
 * a contiguous run of frames. Zero disables plan retention and lookup. */
void rune_gl_frame_layer_plan(RuneGL *renderer, uint64_t generation);
uint64_t rune_gl_layer_plan_hits(const RuneGL *renderer);
/* Pairs of content hashes in scope order. Borrowed for the duration of
 * a single drawing call. A zero pair means this scope must be redrawn. */
void rune_gl_frame_layer_content(RuneGL *renderer, const uint64_t *pairs, size_t count);
/* Borrowed job and range tables for the next production draw. Both tables
 * reference the unmodified instance stream. Clear them after submission. */
void rune_gl_frame_tiles(RuneGL *renderer, const RuneGLTileJob *jobs, size_t count,
                         const RuneGLTileRun *runs, size_t run_count);
typedef struct {
    /* Resident textures, their bytes, and cumulative cache admissions. */
    uint64_t count, bytes, allocations, hits, misses, evictions, passes, generation;
    /* Live retained and isolated scope storage, excluding parked targets, the
     * presentation target and filter scratch. Allocation count is cumulative. */
    uint64_t active_count, active_bytes, target_allocations;
} RuneGLLayerCacheStats;

/* Cache entries belong to the current renderer. The caller clears them before
 * assigning the renderer to a different runtime. All operations run with its
 * context current. Querying with a null result returns the required count. */
/* Current storage owned by the layer compositor, including parked and filter
 * targets. The drawable, window presentation surface, and atlases are excluded. */
typedef struct { size_t plan_capacity; uint64_t texture_bytes, filter_bytes; } RuneGLLayerStorage;
RuneGLLayerStorage rune_gl_layer_storage(const RuneGL *renderer);

void rune_gl_layer_cache_budget(RuneGL *renderer, uint64_t bytes);
void rune_gl_layer_cache_clear(RuneGL *renderer);
void rune_gl_layer_cache_remove(RuneGL *renderer, RuneGLCachedLayer layer);
void rune_gl_integrated_spares(RuneGL *renderer, int integrated);
int rune_gl_trim_spares(RuneGL *renderer, int all);
void rune_gl_window_rest(RuneGL *renderer, int all);
/* Full rest after pruning a live budgeted atlas. Draw lists retire in both modes. */
void rune_gl_window_rest_keeping_images(RuneGL *renderer);
void rune_gl_reset_drawn_frame_buffers(RuneGL *renderer);
RuneGLLayerCacheStats rune_gl_layer_cache_stats(RuneGL *renderer);
int rune_gl_layer_cache_contains(RuneGL *renderer, RuneGLCachedLayer layer);
size_t rune_gl_layer_cache_entries(RuneGL *renderer, RuneGLCachedLayer *out, size_t capacity);

#ifdef __cplusplus
}
#endif
#endif

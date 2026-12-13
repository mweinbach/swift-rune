#ifndef RUNE_GL_LAYERS_H
#define RUNE_GL_LAYERS_H

#include "gl_api.h"
#include "RuneGLLayerCache.h"

typedef struct RuneGLLayers RuneGLLayers;
size_t rune_layers_cpu_bytes(const RuneGLLayers *layers);
size_t rune_layers_program_count(const RuneGLLayers *layers);
int rune_layers_atlas_resize(RuneGLLayers *layers, size_t pages);
int rune_layers_atlas_size(RuneGLLayers *layers, size_t index, uint32_t w, uint32_t h,
                           char *error, size_t capacity);
int rune_layers_atlas_match(RuneGLLayers *layers, size_t slot, const uint32_t *run);
void rune_layers_atlas_seal(RuneGLLayers *layers, size_t slot, const uint32_t *run);
int rune_layers_atlas_bind(RuneGLLayers *layers, size_t index, int clear);
GLuint rune_layers_atlas_texture(const RuneGLLayers *layers, size_t index);
void rune_layers_atlas_finish(RuneGLLayers *layers);
int rune_layers_pin(RuneGLLayers *layers, const char *vertex, const char *fragment,
                    char *error, size_t capacity);
void rune_layers_unpin(RuneGLLayers *layers);
void rune_layers_enable_pin(RuneGLLayers *layers, int enabled);
uint64_t rune_layers_pinned_draws(const RuneGLLayers *layers);
void rune_layers_capture(RuneGLLayers *layers, int active, int floating, int straight);
void rune_layers_load_root(RuneGLLayers *layers, GLuint source);
int rune_layers_scroll(RuneGLLayers *layers, RuneGLScrollBlit blit, const int32_t *edges, int count);
void rune_layers_scroll_idle(RuneGLLayers *layers, int partial);
int rune_layers_floating_root(const RuneGLLayers *layers);
RuneGLPassTarget rune_layers_check_root(const RuneGLLayers *layers);
int rune_layers_begin_check(RuneGLLayers *layers);
void rune_layers_end_check(RuneGLLayers *layers);
void rune_layers_backdrops(RuneGLLayers *layers, const RuneGLBackdrop *records, size_t count);
RuneGLBackdropStats rune_layers_backdrop_stats(const RuneGLLayers *layers);

int rune_layers_cached_backdrop(RuneGLLayers *layers, const void *instances, const void *instance128,
                                 const float *primitive, int x0, int y0, int x1, int y1,
                                 char *error, size_t capacity);

void rune_layers_cache_budget(RuneGLLayers *layers, uint64_t bytes);
RuneGLDropShadowStats rune_layers_drop_shadow_stats(const RuneGLLayers *layers);
RuneGLLayerBlurStats rune_layers_blur_stats(const RuneGLLayers *layers);
void rune_layers_frame_plan(RuneGLLayers *layers, uint64_t generation);
uint64_t rune_layers_plan_hits(const RuneGLLayers *layers);
void rune_layers_content(RuneGLLayers *layers, const uint64_t *pairs, size_t count);
void rune_layers_cache_clear(RuneGLLayers *layers);
void rune_layers_cache_remove(RuneGLLayers *layers, RuneGLCachedLayer layer);
void rune_layers_window_rest(RuneGLLayers *layers, int all);
void rune_layers_integrated_spares(RuneGLLayers *layers, int integrated);
int rune_layers_trim_spares(RuneGLLayers *layers, int all);
void rune_layers_trim_unused(RuneGLLayers *layers);
void rune_layers_release_damage_copy(RuneGLLayers *layers);
void rune_layers_resources(const RuneGLLayers *layers, RuneGLResources *usage);
RuneGLAllocation rune_layers_pinned_backdrops(const RuneGLLayers *layers);
RuneGLLayerStorage rune_layers_storage(const RuneGLLayers *layers);
RuneGLLayerCacheStats rune_layers_cache_stats(RuneGLLayers *layers);
int rune_layers_cache_contains(RuneGLLayers *layers, RuneGLCachedLayer id);
size_t rune_layers_cache_entries(RuneGLLayers *layers, RuneGLCachedLayer *out, size_t capacity);
int rune_layers_prepare_format(RuneGLLayers *layers, int srgb_blend, int match_surface);
RuneGLLayerLimits rune_layers_limits(const RuneGLLayers *layers);
size_t rune_layers_cache_textures(const RuneGLLayers *layers, RuneGLCachedTexture *out, size_t capacity);
void rune_layers_cache_begin(RuneGLLayers *layers, const RuneGLTileJob *jobs, size_t count);
/* 0 failed, 1 composited a cached hit, 2 bound a fresh tile for drawing. */
int rune_layers_begin_tile(RuneGLLayers *layers, const RuneGLTileJob *job, const float *marker,
                           const void *instance128, char *error, size_t capacity);
void rune_layers_end_tile(RuneGLLayers *layers, const RuneGLTileJob *job, const float *marker,
                          const void *instance128);
int rune_layers_cache_composite(RuneGLLayers *layers, const float *marker, const void *instance128);

RuneGLLayers *rune_layers_create(const RuneGLAPI *gl, int es, const char *vertex,
                                 const char *fragment, char *error, size_t capacity);
void rune_layers_destroy(RuneGLLayers *layers);
int rune_layers_configure_present(RuneGLLayers *layers, const char *vertex, const char *fragment,
                                  char *error, size_t capacity);
int rune_layers_configure_blur(RuneGLLayers *layers, const char *vertex, const char *fragment,
                               char *error, size_t capacity);
int rune_layers_frame(RuneGLLayers *layers, int width, int height, int srgb_blend, int production,
                      char *error, size_t capacity);
typedef int (*RuneShaderImage)(const void *context, uint32_t page, GLuint *texture, uint32_t *flags);
void rune_layers_element_shaders(RuneGLLayers *layers, const uint32_t *records, size_t count,
                                 const void *context, RuneShaderImage image);
void rune_layers_filters(RuneGLLayers *layers, const uint32_t *records, size_t count);
void rune_layers_fade_stops(RuneGLLayers *layers, float lo, float hi);
void rune_layers_clear_root(RuneGLLayers *layers, const float *clear, GLuint atlas);
int rune_layers_marker(RuneGLLayers *layers, int kind, const float *primitive,
                       char *error, size_t capacity);
int rune_layers_frame_marker(RuneGLLayers *layers, int kind, const float *adapted36,
                             const void *instance128, char *error, size_t capacity);
int rune_layers_additive(const RuneGLLayers *layers);
/* Isolated, immobile prefix and suffix scopes live as one resolved target each. */
void rune_layers_pose_release(RuneGLLayers *layers);
int rune_layers_pose_allocate(RuneGLLayers *layers, size_t count);
int rune_layers_pose_close(RuneGLLayers *layers, size_t index, char *error, size_t capacity);
int rune_layers_pose_ready(const RuneGLLayers *layers, size_t count);
int rune_layers_pose_composite(RuneGLLayers *layers, size_t index);
/* Rewind the ordered layer plan for a new damage rect. Applies only to
 * final root composites. Negative right/bottom clear the restriction. */
void rune_layers_damage_clip(RuneGLLayers *layers, int left, int top, int right, int bottom);
int rune_layers_plan(RuneGLLayers *layers, const void *instances, size_t count, int width, int height,
                     char *error, size_t capacity);
void rune_layers_target_geometry(const RuneGLLayers *layers, int *x, int *y, int *width, int *height);
int rune_layers_inline_clip(RuneGLLayers *layers, const void *instance, int out[4]);
int rune_layers_should_skip(RuneGLLayers *layers, const void *instance128);
GLenum rune_layers_effect_target(const RuneGLLayers *layers, int *in_layer);
int rune_layers_effect_begin(RuneGLLayers *layers, const void *instance128, GLuint *effect_fbo,
                            GLuint *backdrop_tex, int clip_xywh[4], char *error, size_t capacity);
void rune_layers_effect_end(RuneGLLayers *layers, const int clip_xywh[4], int commit);
int rune_layers_present(RuneGLLayers *layers, unsigned framebuffer, char *error, size_t capacity);

#endif

#ifndef RUNE_GL_FRAME_H
#define RUNE_GL_FRAME_H
#include "CRuneGLSurface.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Members of a packed root backdrop batch are contiguous. The records
 * describe the first half-resolution mip in top-left texel coordinates.
 * The complete table is borrowed for a single production submission. */
typedef struct {
    uint32_t at, group_first, group_count, levels;
    float share;
    float left, top, right, bottom;
    float origin_x, origin_y;
    uint32_t tile_x, tile_y, tile_width, tile_height;
    uint32_t pyramid_width, pyramid_height;
} RuneGLBackdrop;
typedef struct {
    uint32_t batches, passes, composites, cached;
    uint64_t epoch;
} RuneGLBackdropStats;
void rune_gl_frame_backdrops(RuneGL *renderer, const RuneGLBackdrop *records, size_t count);
RuneGLBackdropStats rune_gl_backdrop_stats(const RuneGL *renderer);

/* A depth-first list of blur work and composite commands. The renderer
 * borrows the records (12 words each) and 128-byte instances through draw. */
typedef struct { uint32_t pages, blur_passes, commands; } RuneGLBlurAtlasStats;
int rune_gl_prepare_blur_atlas(RuneGL *renderer, const char *vertex, const char *fragment);
void rune_gl_frame_blur_atlas(RuneGL *renderer, const uint32_t *runs, size_t count,
                              size_t first_composite, const void *vertices, size_t vertex_count);
size_t rune_gl_layer_cpu_bytes(const RuneGL *renderer);
/// Linked built-in programs only. Element shader handles belong to the caller.
size_t rune_gl_linked_program_count(const RuneGL *renderer);
RuneGLBlurAtlasStats rune_gl_blur_atlas_stats(const RuneGL *renderer);

/* Ordered, borrowed one-leaf cutouts. Each record contains 32 words:
 * layer index, leaf index, image page and reserved word followed by seven
 * vec4 uniforms (clip, fade low and high halves, four circles). */
int rune_gl_prepare_cutout(RuneGL *renderer, const char *vertex, const char *fragment);
void rune_gl_frame_cutouts(RuneGL *renderer, const uint32_t *records, size_t count);

/* A compact stream borrows run records {wide_start, wide_end, vertex_start,
 * style_block, page}, 24-byte vertices, 64-byte style entries and delta ranges
 * {first, count} for the duration of one production draw. */
typedef struct {
    const void *runs;
    size_t run_count, wide_count;
    const void *vertices;
    size_t vertex_count, vertex_first, vertex_length;
    const void *styles;
    size_t style_count;
    const uint32_t *style_spans;
    size_t style_span_count;
} RuneGLCompactInput;

int rune_gl_prepare_compact(RuneGL *renderer, const char *vertex, const char *fragment,
                            char *error, size_t capacity);
/* High bit of each run's block index selects the dual-source compact
 * LCD program. The low 31 bits retain the dynamic style block index. */
int rune_gl_prepare_compact_lcd(RuneGL *renderer, const char *vertex, const char *fragment,
                                char *error, size_t capacity);
/* Compile on the current device. Two means a nonblocking link is still
 * pending. Pass null sources to poll or wait for a submitted build. */
int rune_gl_compile_compact(RuneGL *renderer, int lcd, const char *vertex, const char *fragment,
                            int wait, char *error, size_t capacity);
/* Wide LCD runs share the atlas fragment branch with compact glyphs
 * and use ordinary instance records. Other glyph runs use Windfoil. */
int rune_gl_compile_lcd_atlas(RuneGL *renderer, const char *vertex, const char *fragment,
                              int wait, char *error, size_t capacity);
void rune_gl_enable_lcd_atlas(RuneGL *renderer, int enabled);
uint64_t rune_gl_lcd_atlas_draws(const RuneGL *renderer);
void rune_gl_cancel_compact(RuneGL *renderer);
int rune_gl_compact_allowed(const RuneGL *renderer);
int rune_gl_compact_needs_full(const RuneGL *renderer, size_t glyphs, size_t styles);
int rune_gl_compact_glyphs(RuneGL *renderer, const RuneGLCompactInput *input);
int rune_gl_trim_compact(RuneGL *renderer, size_t glyphs, size_t styles);

/* Tight upload-only replacements for exactly aligned images. Each triple
 * contains a wide start, item count and start in the borrowed replacement
 * array. CPU records remain unchanged for damage, cache and page selection. */
int rune_gl_image_promotions(RuneGL *renderer, const uint32_t *triples, size_t span_count,
                             const void *replacements, size_t replacement_count, size_t wide_count);

/* Optional diagnostic tap on actually emitted draws. Flags: 1 compact,
 * 2 layer, 4 LCD, 8 spring, 16 pinned. Cleared by the caller when frame encoding ends. */
typedef void (*RuneGLGlyphObserver)(void *user, size_t first, size_t count, uint32_t flags);
void rune_gl_glyph_observer(RuneGL *renderer, RuneGLGlyphObserver observer, void *user);

/* The spring caller retains the exact, immutable RenderInstance storage submitted
 * on the previous successful frame. A zero hint always uploads the next buffer. */
void rune_gl_reuse_spring_instances(RuneGL *renderer, int same_storage);

/* A generation names bytes in one resident production instance buffer.
 * The caller may borrow a sorted, non-overlapping table of (start, length)
 * instance pairs for the next draw. Stale generations, growth beyond capacity,
 * or invalid ranges always use a fresh full write. Clear before freeing pairs. */
typedef struct RuneGLInstanceReceipt {
    uint64_t generation;
    size_t capacity, count;
    int partial;
} RuneGLInstanceReceipt;
RuneGLInstanceReceipt rune_gl_instance_receipt(const RuneGL *renderer);
void rune_gl_instance_spans(RuneGL *renderer, uint64_t generation, const uint32_t *pairs, size_t count);

/* Each slot holds a program specialized to one RenderInstance kind.
 * A failed build leaves unrelated slots available. The draw table is a
 * borrowed sequence of sorted (start, end, slot, reserved) tuples. Gaps
 * use the ordinary program. Clear the table before releasing its storage. */
int rune_gl_pin_frame(RuneGL *renderer, unsigned slot, const char *vertex, const char *fragment,
                      char *error, size_t capacity);
int rune_gl_pinned_runs(RuneGL *renderer, const uint32_t *runs, size_t count, size_t wide_count);
uint64_t rune_gl_pinned_draws(const RuneGL *renderer, unsigned slot);
/* Scope the independent fullscreen composite specialization to one frame. */
void rune_gl_pinned_layer(RuneGL *renderer, int enabled);

/* Caller verified that the initial full-screen opaque rectangle matches the
 * attachment's clear exactly. Scope this hint to one frame, including poses. */
void rune_gl_frame_ground(RuneGL *renderer, int cleared);

/* Per-instance index of the nearest safe opaque cover, UINT32_MAX if visible.
 * The table is borrowed for a single frame, and ignored for GPU springs. */
void rune_gl_instance_occlusion(RuneGL *renderer, const uint32_t *covered_by, size_t count);

/* Borrow contiguous (start, end, glyph page, image page) tables for the next
 * frame. A missing or incompatible table falls back to local page discovery. */
int rune_gl_instance_batches(RuneGL *renderer, const uint32_t *ranges, size_t count, size_t wide_count);

/* Prepare one direct, flat UI stream as [prefix, retained, suffix].
 * The next ordinary production submission uploads textures and instances
 * and records draw bindings, without touching the presentation framebuffer.
 * Pose-only submissions then accept one 16-byte projection and at most two
 * whole 128-byte UI chrome patches. Scissor uses top-left XYWH pixels. */
int rune_gl_prepare_pose(RuneGL *renderer, uint32_t prefix_end, uint32_t retained_end, uint32_t count);
int rune_gl_pose_armed(const RuneGL *renderer, int width, int height, int srgb_blend);
void rune_gl_disarm_pose(RuneGL *renderer);
int rune_gl_draw_pose(RuneGL *renderer, const float clear[4], const float projection[4],
                      const uint32_t scissor[4], const uint32_t *slots, const void *patches, size_t count,
                      char *error, size_t capacity);

/* Configure the production RenderInstance pipeline. The RuneRef pipeline remains
 * available on the same context for GPU differential tests and replay.
 * Returns 0 on failure, 1 on success or 2 when the device refused the optional
 * blur shader. In the latter case error describes the refusal; the production
 * pipeline is usable and layers draw unfiltered without a working blur shader. */
int rune_gl_configure_frame(RuneGL *renderer, const char *vertex, const char *fragment,
                            const char *fullscreen, const char *blur, char *error, size_t capacity);
/* Whether frame page uploads can use the plain RGBA8 representation.
 * The reference pipeline keeps its own transfer format on the same context. */
int rune_gl_frame_plain_images(const RuneGL *renderer);
/* Optional specializations of the bundled Rune paint ABI. A custom renderer
 * can continue to use its general program for every draw. */
int rune_gl_configure_common_frame(RuneGL *renderer, const char *vertex, const char *fragment,
                                   char *error, size_t capacity);
int rune_gl_configure_mask_fill(RuneGL *renderer, const char *vertex, const char *fragment, int unit_windfoil,
                                char *error, size_t capacity);

/* Prepare an optional glyph pipeline. A refused RGB variant leaves the grayscale
 * outline pipeline intact. Records are 1024 RGBA32UI texels per row; first_row
 * is the earliest modified row in the complete padded store snapshot. */
int rune_gl_outline_eligible(const RuneGL *renderer);
/* A live host can draw grayscale while the driver links the optional
 * subpixel shader. Returns 1 for ready, 2 for pending, 0 for unavailable.
 * Pass null sources to poll an existing link and wait != 0 to drain it. */
int rune_gl_compile_subpixel(RuneGL *renderer, const char *vertex, const char *fragment, int wait,
                             char *error, size_t size);
void rune_gl_cancel_subpixel(RuneGL *renderer);
int rune_gl_configure_outline(RuneGL *renderer, const char *vertex, const char *fragment, int lcd,
                              char *error, size_t capacity);
/* Packed RGBA32UI texels for [first,end), without row padding. */
int rune_gl_upload_outline_delta(RuneGL *renderer, int first, int end, const uint32_t *delta,
                                 char *error, size_t capacity);
int rune_gl_upload_outline_rows(RuneGL *renderer, int rows, int first_row, const uint32_t *texels,
                                char *error, size_t capacity);
/* Prepare an empty R8 target and populate independent, tightly packed slots,
 * including their one-pixel gutters. Both preserve the host framebuffer. */
int rune_gl_reset_glyph_page(RuneGL *renderer, size_t page, int width, int height, char *error, size_t capacity);
/** Shrink an R8 page on the GPU, preserving [0, rows). Returns 0 on failure without replacing it. */
int rune_gl_trim_glyph_page(RuneGL *renderer, size_t page, int height, int rows, char *error, size_t capacity);
int rune_gl_upload_glyph_slot(RuneGL *renderer, size_t page, int x, int y, int width, int height,
                              const uint8_t *data, char *error, size_t capacity);
/* Fill rectangles in a resident R8 page, optionally replacing its CPU base first.
 * The fill pass restores the host framebuffer. */
int rune_gl_fill_outline_masks(RuneGL *renderer, size_t page, int width, int height, const uint8_t *base,
                               const void *instances, size_t count, char *error, size_t capacity);
/* unit_windfoil is valid only when every component uses ordinary Windfoil at
 * unit scale, with zero dilation and no vertical hint. */
int rune_gl_fill_outline_masks_for_profile(RuneGL *renderer, size_t page, int width, int height, const uint8_t *base,
                                          const void *instances, size_t count, int unit_windfoil, char *error, size_t capacity);
void rune_gl_select_outline(RuneGL *renderer, int active, int lcd);

/* Opt in after configuring the stock Rune frame shaders. Shader replacement resets this flag.
 * RUNE_WHOLE_FRAMES=1 forces whole draws for comparison. The last result is -1 for whole,
 * zero for present-only, or the number of affected rectangles including any scroll copy. */
void rune_gl_enable_frame_damage(RuneGL *renderer, int enable);
/* Borrow the host's proof for one flat instanced draw. Rectangle coordinates
 * are LTRB; count -1 starts a new retained baseline. End the borrow after the
 * draw even if submission failed. Legacy frames keep the internal planner. */
void rune_gl_frame_damage_plan(RuneGL *renderer, const int32_t *edges, int count,
                               const void *previous, size_t previous_count, int verified_images);
/* The host has checked glyph page revisions, resets, raster additions and
 * overwrites against this draw's damage. Without this receipt a glyph region
 * edit invalidates the retained image, including for legacy C callers. */
void rune_gl_frame_damage_glyphs(RuneGL *renderer);
/* The managed planner has validated the current mailbox receipts. Replay
 * the interleaved stream under each scissor only when a placement overlaps. */
void rune_gl_frame_damage_surfaces(RuneGL *renderer, int replay);
/* Optional scroll copy for a validated damage plan. The plan edges describe
 * residual draw scissors. Presentation edges also include the destination. */
typedef struct { uint32_t src_x, src_y, dst_x, dst_y, width, height; } RuneGLScrollBlit;
int rune_gl_last_scroll_blit(const RuneGL *renderer, RuneGLScrollBlit *out);
void rune_gl_frame_damage_scroll(RuneGL *renderer, RuneGLScrollBlit blit,
                                 const int32_t *present, int present_count);
/* Ordered, non-overlapping draw runs per rectangle. Borrowed until
 * rune_gl_end_damage_plan. An empty table redraws just the scissored clear. */
typedef struct { uint32_t rect, first, count; } RuneGLDamageRun;
/* Require the packed filter snapshot that the caller validated before
 * drawing isolated backdrop markers in the listed scissor runs. */
void rune_gl_frame_damage_backdrop(RuneGL *renderer, uint64_t epoch);
/* Supplied runs contain balanced layer scopes approved for redraw.
 * A scroll copy and source-dependent backdrop replay exclude this mode. */
void rune_gl_frame_damage_layers(RuneGL *renderer);

int rune_gl_frame_damage_runs(RuneGL *renderer, const RuneGLDamageRun *runs, size_t count,
                              size_t instance_count);
/* Optional top-left (left,top,right,bottom) scissor per submitted run.
 * Storage is borrowed with the corresponding rune_gl_frame_damage_runs. */
void rune_gl_frame_damage_run_clips(RuneGL *renderer, const int32_t *clips, size_t count);
void rune_gl_end_damage_plan(RuneGL *renderer, int success);
/* Give back the root backing and invalidate its damage history, preserving
 * whether damage is enabled and keeping all other atlas/layer caches. */
void rune_gl_release_damage_copy(RuneGL *renderer);
int rune_gl_damage_current(const RuneGL *renderer);
int rune_gl_trim_damage_active(RuneGL *renderer);
// Called with the renderer context bound, between frames.
void rune_gl_trim_unused(RuneGL *renderer);
/* A nonzero return invalidates the current wide upload receipt. */
int rune_gl_trim_upload_buffers(RuneGL *renderer);
int rune_gl_prepare_instance_capacity(RuneGL *renderer, size_t count);
void rune_gl_prepare_compact_capacity(RuneGL *renderer, size_t glyphs);
/* Borrowed consecutive LTRB coordinates, valid until the next draw. */
const int32_t *rune_gl_last_damage_rects(const RuneGL *renderer);
int rune_gl_last_frame_damage(const RuneGL *renderer);

/* Select borrowed spring coefficient and instance-to-node textures for the spring vertex
 * shader. Supply both names, or zero to disable. State survives shader configuration. */
void rune_gl_frame_springs(RuneGL *renderer, uint32_t tracks, uint32_t ids,
                           float seconds, float fraction);

/* Borrow a sorted table of 42-word filter records for the following draw.
 * Each record is instance index, marker tag and ten vec4s of float bits.
 * Clear the table with NULL, 0 before releasing the supplied storage. */
void rune_gl_frame_filters(RuneGL *renderer, const uint32_t *records, size_t count);

// Custom element programs belong to this context. Records are borrowed
// across a render call and sorted by layer index. Each record consists of
// two UInt32 words (layer index, program) followed by 76 std140 words.
// The caller supplies the origin-relative block for a layer at (0, 0).
// The render pass fills its actual bounds after layer planning.
uint32_t rune_gl_element_program(RuneGL *renderer, const char *fragment, char *error, size_t capacity);
void rune_gl_delete_element_program(RuneGL *renderer, uint32_t program);
void rune_gl_frame_element_shaders(RuneGL *renderer, const uint32_t *records, size_t count);

// Extended variant. Each record holds layer, program, pending mode,
// four page indices (UINT32_MAX for an empty slot), and 124 std140 words.
void rune_gl_frame_element_textures(RuneGL *renderer, const uint32_t *records, size_t count);


/* Set packed piecewise-linear ScrollFade::stops uniforms (f32 bit-casts of two u32s). */
void rune_gl_frame_fade_stops(RuneGL *renderer, float lo, float hi);

/* Set packed 64-byte (4 x vec4) 2D subpixel geometry uniforms for direct outlines and atlas fills. */
void rune_gl_frame_subpixel_geom(RuneGL *renderer, const float geom[16]);

/* Select R8 glyph (channels=1) or RGBA image (channels=4) slots. Page zero uses the
 * regular render arguments. Missing glyphs use the base glyph texture, missing images
 * sample transparent. Each call requires a current, idle device. */
int rune_gl_atlas_page_count(RuneGL *renderer, int channels, size_t count, char *error, size_t capacity);
/* GPU-backed image pages. Reset returns 2 when prior rows were copied,
 * 1 for a zeroed page needing full replay and 0 on failure. Image slots
 * accept exactly width * height * 4 tightly packed RGBA bytes. */
int rune_gl_reset_image_page(RuneGL *renderer, size_t page, int width, int height, int copy_rows,
                             char *error, size_t capacity);
int rune_gl_upload_image_slot(RuneGL *renderer, size_t page, int x, int y, int width, int height,
                              const uint8_t *bytes, size_t count, char *error, size_t capacity);
/* Update known dirty texels from a full row-major snapshot. Edges are half-open. */
int rune_gl_patch_atlas_region(RuneGL *renderer, int channels, size_t page, int width, int height,
                               int x0, int y0, int x1, int y1, const uint8_t *pixels,
                               char *error, size_t capacity);
int rune_gl_upload_atlas_page(RuneGL *renderer, int channels, size_t page, int width, int height, int srgb,
                              const uint8_t *previous, const uint8_t *pixels,
                              char *error, size_t capacity);

/* Instances are 128 bytes: seven float4s followed by a uint4 of packed clip data.
 * Surface insertion points index this exact array. The clear color is straight RGBA.
 * The upload/reuse and current-context requirements of rune_gl_render apply. */
int rune_gl_render_frame(RuneGL *renderer, int width, int height, const float *clear_rgba,
                         int srgb_blend, const void *instances, size_t count,
                         const uint8_t *glyphs, int glyph_width, int glyph_height,
                         const uint8_t *images, int image_width, int image_height,
                         const RuneGLSurfaceDraw *draws, size_t draw_count,
                         char *error, size_t capacity);

#ifdef __cplusplus
}
#endif
#endif

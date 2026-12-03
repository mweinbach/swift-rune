#ifndef RUNE_GL_PRESENT_DAMAGE_H
#define RUNE_GL_PRESENT_DAMAGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Present-only damage for a whole-drawn surface (a transparent Wayland layer-shell overlay whose
 * swap chain presents dirty rectangles, VK_KHR_incremental_present): each presented frame is
 * compared with the last presented frame whose pixels its instances alone describe
 * (`window/surface/damage.rs::PresentDamage`, upstream c756b5a9e). */
typedef struct RunePresentDamage RunePresentDamage;

typedef struct {
    int width, height;
    uint64_t swap;
    /* Packed ScrollFade stops (f32 bit-casts); -0 and 0 compare alike. */
    float fade_lo, fade_hi;
    uint64_t atlas_resets, atlas_rasterized;
    int atlas_pending_fills, atlas_dirty_rows;
    /* True only when the frame's pixels are its instances alone: not prewarm, no alpha pass,
     * no dirty image pages, no compositor, and the renderer redraws in place. */
    int instances_only;
} RunePresentInput;

RunePresentDamage *rune_present_damage_create(void);
void rune_present_damage_destroy(RunePresentDamage *damage);
/* Plans the dirty LTRB rectangles for the frame about to present (128-byte instances) and records
 * it as the new presented baseline. -1 presents whole; 1..4 rectangles otherwise ({0,0,1,1}
 * when nothing changed). `whole_frames` is RUNE_WHOLE_FRAMES=1. */
int rune_present_damage_plan(RunePresentDamage *damage, const void *instances, size_t count,
                             const RunePresentInput *input, int whole_frames, int32_t rects[16]);
/* Drops the presented baseline so the next frame presents whole. */
void rune_present_damage_reset(RunePresentDamage *damage);
/* RUNE_WHOLE_FRAMES value parsing: exactly "1"; NULL (unset) is 0 (`parse_whole_frames`). */
int rune_parse_whole_frames(const char *value);
/* rune_parse_whole_frames(getenv("RUNE_WHOLE_FRAMES")) (`whole_frames`). */
int rune_whole_frames(void);
/* A layer-shell overlay whose surface presents rectangles, unless whole frames are forced
 * (`overlay_present_damage_with`). */
int rune_overlay_present_damage_enabled(int is_layer, int surface_presents_rects, int whole_frames);

#ifdef __cplusplus
}
#endif

#endif

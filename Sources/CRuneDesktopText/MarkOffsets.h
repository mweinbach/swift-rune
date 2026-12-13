#ifndef RUNE_TEXT_MARK_OFFSETS_H
#define RUNE_TEXT_MARK_OFFSETS_H

// Device-pixel positions relative to the baseline, positive downwards.
// Mirrors rune-text layout/symbol_spacing::run_mark_y_offsets. Apply
// adjustments only to the positioned glyphs, never the source text.
typedef struct { float top, bottom; int active; } RuneMarkEnvelope;

static inline float rune_mark_shift(RuneMarkEnvelope *env, float top, float bottom,
                                    float font_px, int starts_cluster) {
    if (starts_cluster) {
        env->active = bottom > top;
        env->top = top;
        env->bottom = bottom;
        return 0.0f;
    }
    if (!env->active || !(bottom > top) || !(font_px > 0.0f)) return 0.0f;
    const float gap = 0.06f * font_px < 1.0f ? 1.0f : 0.06f * font_px;
    const float above = -0.48f * font_px, below = -0.02f * font_px;
    float dy = 0.0f;
    if (bottom <= above) {
        if (bottom + gap > env->top && top < env->bottom && env->top < above)
            dy = env->top - gap - bottom;
        if (top + dy < env->top) env->top = top + dy;
    } else if (top >= below) {
        if (top - gap < env->bottom && bottom > env->top && env->bottom > below)
            dy = env->bottom + gap - top;
        if (bottom + dy > env->bottom) env->bottom = bottom + dy;
    }
    return dy;
}
#endif

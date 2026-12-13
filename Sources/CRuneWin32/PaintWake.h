#ifndef RUNE_WIN_PAINT_WAKE_H
#define RUNE_WIN_PAINT_WAKE_H
#include <stdint.h>

/* An internal frame request has no update region. A genuine expose stays
   owed even after BeginPaint validates the region, until a full blit lands. */
typedef struct {
    uint32_t depth;
    int internal_queued;
    int rearm;
    int exposed;
} RunePaintWake;
typedef enum {
    RunePaintRequest, RunePaintBeginWM, RunePaintBeginScoped, RunePaintEnd,
    RunePaintDrop, RunePaintAcknowledge
} RunePaintEvent;

typedef enum { RuneBlitSkip, RuneBlitDirty, RuneBlitAll } RuneBlitDecision;

static inline int rune_dib_window_uncovered(int visible, int minimized, int concealed, int cloak_held) {
    return visible && !minimized && !concealed && !cloak_held;
}

static inline RuneBlitDecision rune_dib_decide(int exposed, int resized, int dpi_changed,
                                               int backing_lost, int dirty) {
    if (exposed || resized || dpi_changed || backing_lost) return RuneBlitAll;
    return dirty ? RuneBlitDirty : RuneBlitSkip;
}

static inline int rune_paint_owed(const RunePaintWake *state, int live_region) {
    return state->exposed || live_region;
}

/* Returns one only when the caller must submit RDW_INTERNALPAINT. */
static inline int rune_paint_step(RunePaintWake *state, RunePaintEvent event, int live_region) {
    switch (event) {
    case RunePaintRequest:
        if (state->depth) { state->rearm = 1; return 0; }
        if (state->internal_queued) return 0;
        state->internal_queued = 1;
        return 1;
    case RunePaintBeginWM:
    case RunePaintBeginScoped:
        if (state->depth != UINT32_MAX) ++state->depth;
        if (event == RunePaintBeginScoped && state->internal_queued) state->rearm = 1;
        state->internal_queued = 0;
        if (live_region) state->exposed = 1;
        return 0;
    case RunePaintEnd:
        if (state->depth) --state->depth;
        if (!state->depth && state->rearm) {
            state->rearm = 0;
            state->internal_queued = 1;
            return 1;
        }
        return 0;
    case RunePaintDrop:
        state->internal_queued = 0;
        return 0;
    case RunePaintAcknowledge:
        state->exposed = 0;
        return 0;
    }
    return 0;
}
#endif

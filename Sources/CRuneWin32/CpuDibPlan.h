#ifndef RUNE_WIN_CPU_DIB_PLAN_H
#define RUNE_WIN_CPU_DIB_PLAN_H
#include <stddef.h>
#include <stdint.h>
#include <string.h>

/* Keep the damage planner independent of windows.h. Edges are exclusive,
   in device pixels, and the plan is presented in exactly one BitBlt. */
enum { RUNE_DIB_CLIP_LIMIT = 8 };
typedef struct { int32_t left, top, right, bottom; } RuneDibRect;
typedef struct {
    RuneDibRect bounds, clips[RUNE_DIB_CLIP_LIMIT];
    int count;  /* 0 empty, 1 bounds only, 2...8 disjoint clip region */
} RuneDibPlan;

static inline RuneDibRect rune_dib_clamp(const int32_t *r, int32_t width, int32_t height) {
    RuneDibRect rect = {r[0] < 0 ? 0 : r[0], r[1] < 0 ? 0 : r[1],
                        r[2] > width ? width : r[2], r[3] > height ? height : r[3]};
    return rect;
}
static inline int rune_dib_empty(RuneDibRect r) {
    return r.left >= r.right || r.top >= r.bottom;
}
static inline uint64_t rune_dib_area(RuneDibRect r) {
    return (uint64_t)(r.right - r.left) * (r.bottom - r.top);
}
static inline RuneDibRect rune_dib_union(RuneDibRect a, RuneDibRect b) {
    RuneDibRect joined = {a.left < b.left ? a.left : b.left, a.top < b.top ? a.top : b.top,
                          a.right > b.right ? a.right : b.right, a.bottom > b.bottom ? a.bottom : b.bottom};
    return joined;
}
static inline int rune_dib_coalesces(RuneDibRect a, RuneDibRect b) {
    return (a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom) ||
           (a.top == b.top && a.bottom == b.bottom && (a.left == b.right || a.right == b.left)) ||
           (a.left == b.left && a.right == b.right && (a.top == b.bottom || a.bottom == b.top));
}
static inline int rune_dib_before(RuneDibRect a, RuneDibRect b) {
    if (a.top != b.top) return a.top < b.top;
    if (a.left != b.left) return a.left < b.left;
    if (a.bottom != b.bottom) return a.bottom < b.bottom;
    return a.right < b.right;
}
static inline RuneDibPlan rune_dib_bounds(RuneDibRect bounds) {
    RuneDibPlan plan = {0};
    if (!rune_dib_empty(bounds)) {
        plan.bounds = plan.clips[0] = bounds;
        plan.count = 1;
    }
    return plan;
}
static inline RuneDibPlan rune_dib_plan(const int32_t *rects, int32_t count, int32_t width, int32_t height) {
    RuneDibPlan plan = {0};
    if (!rects || width <= 0 || height <= 0 || count <= 0 || (uint64_t)count > SIZE_MAX / 16) return plan;
    int exceeded = 0;
    for (int32_t i = 0; i < count; i++) {
        RuneDibRect r = rune_dib_clamp(rects + (size_t)i * 4, width, height);
        if (rune_dib_empty(r)) continue;
        plan.bounds = plan.count ? rune_dib_union(plan.bounds, r) : r;
        if (exceeded) continue;
        /* A merge can extend back into an earlier region. */
        for (int j = 0; j < plan.count;) {
            if (!rune_dib_coalesces(r, plan.clips[j])) { j++; continue; }
            r = rune_dib_union(r, plan.clips[j]);
            plan.clips[j] = plan.clips[--plan.count];
            j = 0;
        }
        if (plan.count == RUNE_DIB_CLIP_LIMIT) exceeded = 1;
        else plan.clips[plan.count++] = r;
    }
    if (exceeded || plan.count < 2) return rune_dib_bounds(plan.bounds);
    uint64_t box = rune_dib_area(plan.bounds), dirty = 0;
    for (int i = 0; i < plan.count; i++) dirty += rune_dib_area(plan.clips[i]);
    /* Strictly below 60%, or 85% if at least 256 KiB are skipped. The
       split quotient avoids overflow even on a full signed-32-bit box. */
    uint64_t num = box - dirty >= 65536 ? 17 : 3;
    uint64_t den = num == 17 ? 20 : 5;
    uint64_t limit = box / den * num + (box % den * num + den - 1) / den;
    if (dirty >= limit) return rune_dib_bounds(plan.bounds);
    for (int i = 1; i < plan.count; ++i) {
        RuneDibRect cur = plan.clips[i];
        int j = i;
        while (j > 0 && rune_dib_before(cur, plan.clips[j - 1])) {
            plan.clips[j] = plan.clips[j - 1];
            --j;
        }
        plan.clips[j] = cur;
    }
    return plan;
}

typedef struct {
    uint64_t generation;
    int32_t width, height, stride;
} RuneDibSync;

typedef struct {
    RuneDibSync target;
    int valid, in_flight;
} RuneDibOwnership;

typedef enum { RuneDibSubmit, RuneDibCompleted, RuneDibDrain } RuneDibEvent;
enum { RuneDibWait = 1, RuneDibSyncFull = 2, RuneDibSyncIncremental = 4, RuneDibDispatch = 8 };

/* The order of effects is wait, sync, then dispatch. The asynchronous
   reader has exclusive ownership from dispatch until its completion. */
static inline int rune_dib_step(RuneDibOwnership *state, RuneDibEvent event,
                                RuneDibSync next, int invalidate) {
    int effects = state->in_flight ? RuneDibWait : 0;
    if (event == RuneDibCompleted) {
        if (state->in_flight && invalidate) state->valid = 0;
        state->in_flight = 0;
        return 0;
    }
    if (event == RuneDibDrain) {
        state->in_flight = 0;
        if (invalidate) state->valid = 0;
        return effects;
    }
    RuneDibSync old = state->target;
    if (!state->valid || old.width != next.width || old.height != next.height || old.stride != next.stride)
        effects |= RuneDibSyncFull;
    else if (old.generation != next.generation)
        effects |= next.generation && old.generation == next.generation - 1 ? RuneDibSyncIncremental : RuneDibSyncFull;
    state->target = next;
    state->valid = state->in_flight = 1;
    return effects | RuneDibDispatch;
}

static inline int rune_dib_valid_bytes(size_t length, int32_t stride, int32_t width, int32_t height) {
    if (width <= 0 || height <= 0 || stride / 4 < width) return 0;
    return (uint64_t)(height - 1) * stride + (uint64_t)width * 4 <= length;
}

/* Apply an optional six-field scroll (src x/y, dst x/y, width, height)
   before copying the fresh strips. Neither source nor destination padding
   is part of the visible extent. Reject malformed spans before any write. */
static inline int rune_dib_sync(uint8_t *front, size_t front_size, int32_t front_stride,
                                 const uint8_t *back, size_t back_size, int32_t back_stride,
                                 int32_t width, int32_t height, const int32_t *scroll,
                                 const int32_t *updates, int32_t count) {
    if (!front || !back || !rune_dib_valid_bytes(front_size, front_stride, width, height) ||
        !rune_dib_valid_bytes(back_size, back_stride, width, height) ||
        count < 0 || (count && !updates) || (uint64_t)count > SIZE_MAX / 16) return 0;
    if (scroll) {
        int32_t sx = scroll[0], sy = scroll[1], dx = scroll[2], dy = scroll[3], w = scroll[4], h = scroll[5];
        if (sx < 0 || sy < 0 || dx < 0 || dy < 0 || w <= 0 || h <= 0 ||
            sx > width - w || dx > width - w || sy > height - h || dy > height - h) return 0;
        for (int32_t i = 0; i < h; i++) {
            int32_t row = dy > sy ? h - 1 - i : i;
            memmove(front + (size_t)(dy + row) * front_stride + (size_t)dx * 4,
                    front + (size_t)(sy + row) * front_stride + (size_t)sx * 4, (size_t)w * 4);
        }
    }
    for (int32_t i = 0; i < count; i++) {
        RuneDibRect r = rune_dib_clamp(updates + (size_t)i * 4, width, height);
        if (rune_dib_empty(r)) continue;
        for (int32_t y = r.top; y < r.bottom; y++) {
            memcpy(front + (size_t)y * front_stride + (size_t)r.left * 4,
                   back + (size_t)y * back_stride + (size_t)r.left * 4, (size_t)(r.right - r.left) * 4);
        }
    }
    return 1;
}
#endif

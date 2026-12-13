/* This file exercises the production C reducers on any supported host. */
#include "CpuDibPlan.h"
#include "PaintWake.h"
#include <assert.h>
#include <stdio.h>

static void damage(void) {
    const int32_t corners[] = {1856,1016,1920,1080, 0,0,64,64};
    RuneDibPlan plan = rune_dib_plan(corners, 2, 1920, 1080);
    assert(plan.count == 2 && plan.clips[0].left == 0 && plan.clips[1].top == 1016);
    assert(rune_dib_area(plan.bounds) == 1920 * 1080);
    int32_t dense[] = {0,0,30,60, 70,0,100,60};
    assert(rune_dib_plan(dense, 2, 100, 60).count == 1);
    dense[2] = 29;
    assert(rune_dib_plan(dense, 2, 100, 60).count == 2);
    int32_t large[] = {0,0,400,1000, 550,0,1000,1000};
    assert(rune_dib_plan(large, 2, 1000, 1000).count == 1);
    large[2]--;
    assert(rune_dib_plan(large, 2, 1000, 1000).count == 2);
    const int32_t edges[] = {0,0,32,16, 0,16,10,32, 44,0,47,16, 32,0,44,16, 40,2,50,15, 190,110,200,130};
    plan = rune_dib_plan(edges, 6, 200, 130);
    assert(plan.count == 3 && plan.clips[0].right == 50 && plan.clips[1].right == 10);
    int32_t many[40];
    for (int i = 0; i < 10; i++) {
        many[4*i] = 20 * i;
        many[4*i+1] = 0;
        many[4*i+2] = 20 * i + 1;
        many[4*i+3] = 1;
    }
    assert(rune_dib_plan(many, 8, 200, 50).count == 8);
    plan = rune_dib_plan(many, 10, 200, 50);
    assert(plan.count == 1 && plan.bounds.right == 181);
    const int32_t invalid[] = {0,2,4,2, 9,0,4,5, 200,200,220,222, -5,-5,5,12};
    assert(!rune_dib_plan(invalid, 3, 100, 100).count);
    plan = rune_dib_plan(invalid, 4, 100, 10);
    assert(plan.count == 1 && plan.bounds.left == 0 && plan.bounds.bottom == 10);
    const int32_t giant[] = {0,0,1,1, INT32_MAX-1,INT32_MAX-1,INT32_MAX,INT32_MAX};
    assert(rune_dib_plan(giant, 2, INT32_MAX, INT32_MAX).count == 2);
    assert(!rune_dib_plan(giant, 2, 0, INT32_MAX).count);
}

static void generations(void) {
    RuneDibOwnership state = {0};
    RuneDibSync target = {10,64,60,512};
    assert(rune_dib_step(&state, RuneDibSubmit, target, 0) == (RuneDibSyncFull | RuneDibDispatch));
    assert(rune_dib_step(&state, RuneDibSubmit, target, 0) == (RuneDibWait | RuneDibDispatch));
    target.generation++;
    assert(rune_dib_step(&state, RuneDibSubmit, target, 0) ==
           (RuneDibWait | RuneDibSyncIncremental | RuneDibDispatch));
    assert(rune_dib_step(&state, RuneDibCompleted, target, 0) == 0 && state.valid);
    assert(rune_dib_step(&state, RuneDibSubmit, target, 0) == RuneDibDispatch);
    target.generation += 2;
    assert(rune_dib_step(&state, RuneDibSubmit, target, 0) ==
           (RuneDibWait | RuneDibSyncFull | RuneDibDispatch));
    assert(rune_dib_step(&state, RuneDibCompleted, target, 1) == 0 && !state.valid);
    assert(rune_dib_step(&state, RuneDibSubmit, target, 0) == (RuneDibSyncFull | RuneDibDispatch));
    assert(rune_dib_step(&state, RuneDibDrain, target, 0) == RuneDibWait && state.valid);
    target.stride += 64;
    assert(rune_dib_step(&state, RuneDibSubmit, target, 0) == (RuneDibSyncFull | RuneDibDispatch));
    target.height += 1;
    assert(rune_dib_step(&state, RuneDibSubmit, target, 0) & RuneDibSyncFull);
    target.generation = UINT64_MAX;
    assert(rune_dib_step(&state, RuneDibSubmit, target, 0) & RuneDibSyncFull);
    target.generation = 0;
    assert(rune_dib_step(&state, RuneDibSubmit, target, 0) & RuneDibSyncFull);
    assert(rune_dib_step(&state, RuneDibDrain, target, 1) == RuneDibWait);
    assert(!state.valid && !state.in_flight);
}

static void synchronization(void) {
    enum { W = 63, H = 79, FS = 277, BS = 303 };
    uint8_t front[FS * H], back[BS * H], next[BS * H];
    memset(front, 0xa5, sizeof front);
    for (size_t i = 0; i < sizeof back; i++) back[i] = (uint8_t)(i + i / 7);
    int32_t all[] = {0,0,W,H};
    assert(rune_dib_sync(front, sizeof front, FS, back, sizeof back, BS, W, H, NULL, all, 1));
    for (int turn = 0; turn < 300; turn++) {
        int dy = 1 + (turn % 29);
        int from = turn & 1 ? dy : 0, to = dy - from;
        int32_t scroll[] = {0,from,0,to,W,H-dy};
        int32_t uploads[] = {0,from ? H-dy : 0,W,from ? H : dy};
        memset(next, (uint8_t)turn, sizeof next);
        for (int y = 0; y < H-dy; y++) memcpy(next + (to+y)*BS, back + (from+y)*BS, W*4);
        memcpy(back, next, sizeof back);
        assert(rune_dib_sync(front, sizeof front, FS, back, sizeof back, BS, W, H, scroll, uploads, 1));
        for (int row = 0; row < H; row++) {
            assert(!memcmp(front+row*FS, back+row*BS, W*4));
            for (int i = W*4; i < FS; i++) assert(front[row*FS+i] == 0xa5);
        }
    }
    int32_t invalid[] = {0,0,0,0,INT32_MAX,1};
    assert(!rune_dib_sync(front, sizeof front, FS, back, sizeof back, BS, W, H, invalid, NULL, 0));
    assert(!rune_dib_sync(front, sizeof front, W*4-1, back, sizeof back, BS, W, H, NULL, all, 1));
    assert(!rune_dib_sync(front, 1, FS, back, sizeof back, BS, W, H, NULL, all, 1));
    assert(!rune_dib_sync(front, sizeof front, FS, back, 1, BS, W, H, NULL, all, 1));
}

static void wake(void) {
    RunePaintWake wake = {0};
    assert(rune_dib_decide(0,0,0,0,0) == RuneBlitSkip);
    for (unsigned mask = 0; mask < 16; ++mask)
        assert(rune_dib_window_uncovered(mask & 1, mask & 2, mask & 4, mask & 8) == (mask == 1));
    assert(rune_dib_decide(0,0,0,0,1) == RuneBlitDirty);
    for (int reasons = 1; reasons < 16; reasons++) {
        assert(rune_dib_decide(reasons & 1, reasons & 2, reasons & 4, reasons & 8, 0) == RuneBlitAll);
        assert(rune_dib_decide(reasons & 1, reasons & 2, reasons & 4, reasons & 8, 1) == RuneBlitAll);
    }
    assert(!rune_paint_owed(&wake, 0) && rune_paint_owed(&wake, 1));
    assert(rune_paint_step(&wake, RunePaintRequest, 0));
    assert(!rune_paint_step(&wake, RunePaintRequest, 0));
    assert(!rune_paint_step(&wake, RunePaintBeginScoped, 1) && wake.exposed && wake.rearm);
    assert(!rune_paint_step(&wake, RunePaintBeginWM, 0) && !wake.internal_queued && wake.depth == 2);
    assert(!rune_paint_step(&wake, RunePaintRequest, 0) && wake.rearm);
    assert(!rune_paint_step(&wake, RunePaintEnd, 0));
    assert(rune_paint_step(&wake, RunePaintEnd, 0) && wake.internal_queued);
    assert(!rune_paint_step(&wake, RunePaintDrop, 0) && !wake.internal_queued);
    assert(rune_paint_owed(&wake, 0));
    assert(!rune_paint_step(&wake, RunePaintBeginWM, 0));
    assert(!rune_paint_step(&wake, RunePaintEnd, 0));
    assert(rune_paint_owed(&wake, 0)); /* no acknowledgment on failed full copy */
    assert(!rune_paint_step(&wake, RunePaintAcknowledge, 0));
    assert(!rune_paint_owed(&wake, 0));
}
int main(void) {
    damage(); generations(); synchronization(); wake();
    puts("DIB damage, presentation ownership, 300 scroll frames and paint wakes passed");
}

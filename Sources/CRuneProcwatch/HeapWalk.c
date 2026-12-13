#include "CRuneProcwatch.h"
#include <stdlib.h>

static uint64_t add64(uint64_t value, uint64_t increment) {
    return increment > UINT64_MAX - value ? UINT64_MAX : value + increment;
}

bool rune_heap_walk(const RuneHeapSource *source, RuneHeapRegion *regions, size_t nr,
                    RuneHeapBigBlock *big, size_t nb, RuneHeapStatistics *result) {
    if (!source || !source->lock || !source->unlock || !source->next || !result ||
        (!regions && nr) || (!big && nb)) return false;
    RuneHeapStatistics s = {0};
    if (!source->lock(source->context)) return false;

    /* HeapWalk forbids touching the allocator, including indirect allocations
       in language runtimes. The native callbacks use only stack storage. */
    RuneHeapEntry e;
    while (source->next(source->context, &e)) {
        if (e.flags & RUNE_HEAP_REGION) {
            if (s.regions < nr)
                regions[s.regions++] = (RuneHeapRegion){e.address, e.committed, e.uncommitted};
            else if (s.dropped_regions < SIZE_MAX) ++s.dropped_regions;
        } else if (e.flags & RUNE_HEAP_ENTRY_BUSY) {
            s.busy = add64(s.busy, e.size);
            s.blocks = add64(s.blocks, 1);
            if (e.size >= RUNE_HEAP_BIG_BLOCK) {
                if (s.big < nb)
                    big[s.big++] = (RuneHeapBigBlock){e.address, e.size};
                else if (s.dropped_big < SIZE_MAX) ++s.dropped_big;
            }
        }
    }
    source->unlock(source->context);
    *result = s;
    return true;
}

static size_t needed(size_t count, size_t dropped, size_t limit) {
    if (count >= limit - RUNE_HEAP_RETRY_SLACK ||
        dropped >= limit - RUNE_HEAP_RETRY_SLACK - count) return limit;
    return count + dropped + RUNE_HEAP_RETRY_SLACK;
}

bool rune_heap_collect(const RuneHeapSource *source, uintptr_t handle,
                       RuneHeapVisitor visitor, void *context) {
    if (!visitor) return false;
    RuneHeapRegion regions[RUNE_HEAP_STACK_REGIONS];
    RuneHeapBigBlock big[RUNE_HEAP_STACK_BIG];
    RuneHeapStatistics first;
    if (!rune_heap_walk(source, regions, RUNE_HEAP_STACK_REGIONS,
                        big, RUNE_HEAP_STACK_BIG, &first)) return false;

    if (first.dropped_regions || first.dropped_big) {
        size_t nr = needed(first.regions, first.dropped_regions, RUNE_HEAP_MAX_REGIONS);
        size_t nb = needed(first.big, first.dropped_big, RUNE_HEAP_MAX_BIG);
        RuneHeapRegion *r = calloc(nr, sizeof(*r));
        RuneHeapBigBlock *b = calloc(nb, sizeof(*b));
        RuneHeapStatistics second;
        bool retry = r && b && rune_heap_walk(source, r, nr, b, nb, &second);
        if (retry) visitor(context, handle, &second, r, b);
        free(r);
        free(b);
        if (retry) return true;
    }
    visitor(context, handle, &first, regions, big);
    return true;
}

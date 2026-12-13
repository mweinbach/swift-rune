#ifndef RUNE_PROBE_ALLOCATION_COUNTER_H
#define RUNE_PROBE_ALLOCATION_COUNTER_H

#include <stdint.h>
#include <stddef.h>

typedef struct {
    uint64_t process;
    uint64_t caller;
} RuneProbeAllocations;

int rune_probe_allocation_counter_available(void);
void rune_probe_count_allocations(void);
RuneProbeAllocations rune_probe_stop_counting(void);

typedef enum {
    RUNE_PROBE_NOT_RELEASED,
    RUNE_PROBE_ZEROED,
    RUNE_PROBE_DIRTY
} RuneProbeReleaseCheck;

/* The initialized prefix belongs to the caller. Only the test thread's
 * next free or realloc of that address is observed. End each scope even
 * when the allocation survived the test. */
void rune_probe_watch_release(const void *ptr, size_t length);
RuneProbeReleaseCheck rune_probe_end_watch(void);

typedef struct {
    uint64_t allocations;
    int64_t live;
    int64_t peak;
} RuneProbeHeap;

/* Live and peak changes in glibc usable bytes, on the calling thread. */
void rune_probe_heap_begin(void);
RuneProbeHeap rune_probe_heap_snapshot(void);
RuneProbeHeap rune_probe_heap_end(void);

#endif

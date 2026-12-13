#include "CAllocationCounter.h"

#if defined(__linux__) && defined(__GLIBC__)
#include <errno.h>
#include <malloc.h>
#include <stdatomic.h>
#include <stdlib.h>

/* This file links exclusively into the standalone test executable. Counting
 * glibc calls includes allocations made inside Foundation and libswiftCore.
 * Forward through glibc directly so the counter itself never needs a lookup. */
extern void *__libc_malloc(size_t);
extern void *__libc_calloc(size_t, size_t);
extern void *__libc_realloc(void *, size_t);
extern void __libc_free(void *);
extern void *__libc_memalign(size_t, size_t);

static _Atomic int counting;
static _Atomic uint64_t process;
static _Thread_local uint64_t caller;

/* Heap observations for tooling/test_alloc.rs. The hot paths do not call
 * into Swift, allocate, or retain a pointer across a free. */
static _Thread_local uintptr_t watched;
static _Thread_local size_t watched_length;
static _Thread_local RuneProbeReleaseCheck result;
static _Thread_local int heap_active;
static _Thread_local RuneProbeHeap heap;

void rune_probe_heap_begin(void) {
    heap = (RuneProbeHeap){0};
    heap_active = 1;
}
RuneProbeHeap rune_probe_heap_snapshot(void) { return heap; }
RuneProbeHeap rune_probe_heap_end(void) {
    heap_active = 0;
    return heap;
}

void rune_probe_watch_release(const void *ptr, size_t length) {
    watched = (uintptr_t)ptr;
    watched_length = length;
    result = RUNE_PROBE_NOT_RELEASED;
}
RuneProbeReleaseCheck rune_probe_end_watch(void) {
    watched = 0;
    watched_length = 0;
    return result;
}
static void check_release(void *ptr) {
    if (!watched || (uintptr_t)ptr != watched) return;
    watched = 0;
    size_t available = malloc_usable_size(ptr);
    size_t n = watched_length < available ? watched_length : available;
    volatile const unsigned char *bytes = ptr;
    unsigned char residue = 0;
    for (size_t i = 0; i < n; ++i) residue |= bytes[i];
    result = residue ? RUNE_PROBE_DIRTY : RUNE_PROBE_ZEROED;
}

static void *heap_allocation(void *ptr, size_t previous) {
    if (heap_active && ptr) {
        ++heap.allocations;
        heap.live += (int64_t)malloc_usable_size(ptr) - (int64_t)previous;
        if (heap.live > heap.peak) heap.peak = heap.live;
    }
    return ptr;
}

static void record_allocation(void) {
    if (atomic_load_explicit(&counting, memory_order_relaxed)) {
        ++caller;
        atomic_fetch_add_explicit(&process, 1, memory_order_relaxed);
    }
}

void *malloc(size_t size) {
    record_allocation();
    return heap_allocation(__libc_malloc(size), 0);
}

void *calloc(size_t count, size_t size) {
    record_allocation();
    return heap_allocation(__libc_calloc(count, size), 0);
}

void *realloc(void *ptr, size_t size) {
    record_allocation();
    size_t previous = heap_active && ptr ? malloc_usable_size(ptr) : 0;
    uintptr_t prior_watch = watched;
    check_release(ptr);
    void *resized = __libc_realloc(ptr, size);
    if (!resized) {
        if (!size) {
            if (heap_active) heap.live -= (int64_t)previous;
        } else if (prior_watch && !watched) {
            watched = prior_watch;
            result = RUNE_PROBE_NOT_RELEASED;
        }
    }
    return heap_allocation(resized, previous);
}

void free(void *ptr) {
    if (ptr) {
        check_release(ptr);
        if (heap_active) heap.live -= (int64_t)malloc_usable_size(ptr);
    }
    __libc_free(ptr);
}

void *aligned_alloc(size_t alignment, size_t size) {
    record_allocation();
    return heap_allocation(__libc_memalign(alignment, size), 0);
}

int posix_memalign(void **ptr, size_t alignment, size_t size) {
    if (alignment < sizeof(void *) || (alignment & (alignment - 1))) return EINVAL;
    record_allocation();
    void *result = __libc_memalign(alignment, size);
    if (!result) return ENOMEM;
    *ptr = heap_allocation(result, 0);
    return 0;
}

int rune_probe_allocation_counter_available(void) { return 1; }

void rune_probe_count_allocations(void) {
    caller = 0;
    atomic_store(&process, 0);
    atomic_store(&counting, 1);
}

RuneProbeAllocations rune_probe_stop_counting(void) {
    atomic_store(&counting, 0);
    return (RuneProbeAllocations){atomic_load(&process), caller};
}
#else
int rune_probe_allocation_counter_available(void) { return 0; }
void rune_probe_count_allocations(void) {}
RuneProbeAllocations rune_probe_stop_counting(void) { return (RuneProbeAllocations){0, 0}; }
void rune_probe_watch_release(const void *ptr, size_t length) { (void)ptr; (void)length; }
RuneProbeReleaseCheck rune_probe_end_watch(void) { return RUNE_PROBE_NOT_RELEASED; }
void rune_probe_heap_begin(void) {}
RuneProbeHeap rune_probe_heap_snapshot(void) { return (RuneProbeHeap){0}; }
RuneProbeHeap rune_probe_heap_end(void) { return (RuneProbeHeap){0}; }
#endif

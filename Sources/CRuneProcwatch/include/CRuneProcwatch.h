#ifndef CRUNE_PROCWATCH_H
#define CRUNE_PROCWATCH_H

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif

#if defined(__APPLE__)
/* Upper and lower halves hold numer and denom. Zero means unavailable. */
uint64_t rune_procwatch_mach_timebase(void);
#endif

enum {
    RUNE_HEAP_REGION = 0x0001,
    RUNE_HEAP_ENTRY_BUSY = 0x0004,
    RUNE_HEAP_BIG_BLOCK = 256 << 10,
    RUNE_HEAP_STACK_REGIONS = 512,
    RUNE_HEAP_STACK_BIG = 1024,
    RUNE_HEAP_MAX_REGIONS = 16384,
    RUNE_HEAP_MAX_BIG = 32768,
    RUNE_HEAP_RETRY_SLACK = 64
};

typedef struct {
    uintptr_t address;
    size_t size;
    uint16_t flags;
    uint32_t committed, uncommitted;
} RuneHeapEntry;
typedef struct {
    uintptr_t address;
    uint32_t committed, uncommitted;
} RuneHeapRegion;
typedef struct {
    uintptr_t address;
    size_t size;
} RuneHeapBigBlock;
typedef struct {
    size_t regions, dropped_regions, big, dropped_big;
    uint64_t busy, blocks;
} RuneHeapStatistics;

typedef struct {
    void *context;
    bool (*lock)(void *);
    void (*unlock)(void *);
    bool (*next)(void *, RuneHeapEntry *);
} RuneHeapSource;

/* Only called after unlocking. The arrays remain valid for this call. */
typedef void (*RuneHeapVisitor)(void *, uintptr_t, const RuneHeapStatistics *,
                                const RuneHeapRegion *, const RuneHeapBigBlock *);

bool rune_heap_walk(const RuneHeapSource *source, RuneHeapRegion *regions, size_t nr,
                    RuneHeapBigBlock *big, size_t nb, RuneHeapStatistics *result);
bool rune_heap_collect(const RuneHeapSource *source, uintptr_t handle,
                       RuneHeapVisitor visitor, void *context);

/* OTLP/HTTP over loopback only. ipv4_tail provides the low 24 bits of
   a 127/8 address, or select ::1 via ipv6. No hostnames or redirects. */
bool rune_perf_post_local(bool ipv6, uint32_t ipv4_tail, uint16_t port,
                          const uint8_t *json, size_t length);

/* Both probes are limited to the current process. A failed read leaves the
   output untouched, so a missing counter cannot look like a first fault. */
bool rune_perf_thread_major_faults(uint64_t *faults);
bool rune_perf_image_start_boottime(uint64_t *nanoseconds);
#if defined(__APPLE__)
#include <TargetConditionals.h>
#if TARGET_OS_OSX
/* Clock samples use UINT64_MAX for an unavailable timestamp. */
void rune_perf_macos_image_start(uint64_t *realtime, uint64_t *monotonic);
bool rune_perf_macos_process_start(uint64_t *seconds, uint64_t *microseconds);
#endif
#endif

#if defined(__APPLE__) && defined(__arm64__)
#include <TargetConditionals.h>
#if TARGET_OS_OSX
/* The only possible target is the creating thread of this process. */
typedef struct RuneInteractionThread RuneInteractionThread;
RuneInteractionThread *rune_perf_interaction_thread_current(void);
void rune_perf_interaction_thread_destroy(RuneInteractionThread *thread);
uint64_t rune_perf_images_generation(void);
size_t rune_perf_interaction_sample(const RuneInteractionThread *thread,
    uintptr_t *pcs, size_t capacity, bool *waiting, uint64_t *cpu_us, uint64_t *generation);
#endif
#endif

/* Opt in once at startup in an AddressSanitizer build. */
bool rune_allocation_install_traffic(void);
bool rune_allocation_thread_traffic(uint64_t *requests, uint64_t *bytes);

#if defined(__ANDROID__)
/* Android release property or the kernel release when the property is unavailable. */
size_t rune_procwatch_android_release(char *out, size_t capacity);
#endif

#if defined(_WIN32)
/* Cached RtlGetVersion shared by the process monitor and window features.
   Each output is optional. Unavailable versions leave the outputs untouched. */
bool rune_procwatch_windows_version(uint32_t *major, uint32_t *minor, uint32_t *build);
typedef void (*RuneModuleVisitor)(void *, uintptr_t, uint32_t, const uint16_t *, size_t);
typedef void (*RuneAllocationDumper)(uint32_t pid, uint64_t index);

void rune_process_heaps(RuneHeapVisitor visitor, void *context);
void rune_process_modules(RuneModuleVisitor visitor, void *context);
size_t rune_allocation_stack(uintptr_t *frames, size_t count);
void *rune_allocation_zeroed(size_t size);
void rune_allocation_release(void *region);
void rune_allocation_listen(RuneAllocationDumper dump);
#endif

#ifdef __cplusplus
}
#endif
#endif

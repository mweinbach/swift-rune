#include "CRuneProcwatch.h"

// The sanitizer provides a documented, allocation-free callback path. It is
// installed only by an application opting into startup allocation profiling.
#if defined(__has_feature)
#if __has_feature(address_sanitizer) && __has_include(<sanitizer/allocator_interface.h>)
#define RUNE_SANITIZER_TRAFFIC 1
#include <sanitizer/allocator_interface.h>
#include <stdatomic.h>

static _Atomic int installation;
static _Thread_local uint64_t thread_requests, thread_bytes;

__attribute__((no_sanitize("address")))
static void allocated(const volatile void *address, size_t size) {
    if (address) {
        thread_requests++;
        thread_bytes += size;
    }
}

__attribute__((no_sanitize("address")))
static void released(const volatile void *address) { (void)address; }

bool rune_allocation_install_traffic(void) {
    int expected = 0;
    if (!atomic_compare_exchange_strong(&installation, &expected, 1)) return expected == 2;
    const bool enabled = __sanitizer_install_malloc_and_free_hooks(allocated, released) > 0;
    atomic_store(&installation, enabled ? 2 : -1);
    return enabled;
}

bool rune_allocation_thread_traffic(uint64_t *requests, uint64_t *bytes) {
    if (atomic_load(&installation) != 2) return false;
    *requests = thread_requests;
    *bytes = thread_bytes;
    return true;
}
#endif
#endif

#ifndef RUNE_SANITIZER_TRAFFIC
bool rune_allocation_install_traffic(void) { return false; }
bool rune_allocation_thread_traffic(uint64_t *requests, uint64_t *bytes) {
    (void)requests;
    (void)bytes;
    return false;
}
#endif

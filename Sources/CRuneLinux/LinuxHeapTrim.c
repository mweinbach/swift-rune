#include "CRuneLinux.h"
#include <stdlib.h>

#if defined(__linux__) && defined(__GLIBC__)
#include <dlfcn.h>
#include <pthread.h>

/* Keep the deployment baseline independent of glibc 2.33. Calling optional
 * symbols through their native ABI also supports processes interposing malloc. */
typedef struct {
    size_t arena, ordblks, smblks, hblks, hblkhd, usmblks, fsmblks, uordblks, fordblks, keepcost;
} RuneMallinfo2;
typedef struct {
    int arena, ordblks, smblks, hblks, hblkhd, usmblks, fsmblks, uordblks, fordblks, keepcost;
} RuneMallinfo;

static pthread_once_t once = PTHREAD_ONCE_INIT;
static RuneMallinfo2 (*get_info2)(void);
static RuneMallinfo (*get_info)(void);
static int (*trim)(size_t);

static void resolve_symbols(void) {
    get_info2 = dlsym(RTLD_DEFAULT, "mallinfo2");
    if (!get_info2) get_info = dlsym(RTLD_DEFAULT, "mallinfo");
    trim = dlsym(RTLD_DEFAULT, "malloc_trim");
}

uint64_t rune_linux_heap_counter_mask(void) {
    pthread_once(&once, resolve_symbols);
    if (!trim) return 0;
    return get_info2 ? SIZE_MAX : (get_info ? UINT32_MAX : 0);
}

RuneHeapUsage rune_linux_heap_sample(void) {
    pthread_once(&once, resolve_symbols);
    if (get_info2) {
        RuneMallinfo2 info = get_info2();
        return (RuneHeapUsage){info.uordblks, info.hblkhd};
    }
    if (get_info) {
        RuneMallinfo info = get_info();
        return (RuneHeapUsage){(uint32_t)info.uordblks, (uint32_t)info.hblkhd};
    }
    return (RuneHeapUsage){0};
}

int rune_linux_heap_trim(void) {
    pthread_once(&once, resolve_symbols);
    if (!trim) return 0;
    (void)trim(0);
    return 1;
}
#else
uint64_t rune_linux_heap_counter_mask(void) { return 0; }
RuneHeapUsage rune_linux_heap_sample(void) { return (RuneHeapUsage){0}; }
int rune_linux_heap_trim(void) { return 0; }
#endif

void *rune_linux_heap_allocate(uint64_t bytes) {
    if (bytes == 0 || bytes > SIZE_MAX) return NULL;
    volatile unsigned char *p = malloc((size_t)bytes);
    if (!p) return NULL;
    /* Defeat elision and fault in at most the two endpoint pages. */
    p[0] = 0xa5;
    p[bytes - 1] = 0x5a;
    return (void *)p;
}
void rune_linux_heap_release(void *ptr) { free(ptr); }

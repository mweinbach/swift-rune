#ifndef RUNE_GL_UPLOAD_COOLDOWN_H
#define RUNE_GL_UPLOAD_COOLDOWN_H

#include <stddef.h>
#include <stdint.h>

/* Same hysteresis as RuneStaging.BufferCooldown. Quantities within one
 * tracker must all have the same unit (bytes or fixed-stride elements). */
typedef struct RuneGLUploadCooldown {
    size_t deferred;
    unsigned quiet_ticks;
} RuneGLUploadCooldown;

static inline size_t rune_upload_power_of_two(size_t needed) {
    size_t cap = 1;
    while (cap < needed && cap <= SIZE_MAX / 2) cap *= 2;
    return cap >= needed ? cap : needed;
}

/* Byte counterpart of RuneStaging.grownBufferCapacity for 128-byte
 * instances. The caller validates needed <= PTRDIFF_MAX before allocating. */
static inline size_t rune_upload_instance_growth(size_t current, size_t needed) {
    const size_t quantum = 32u << 10;
    size_t ceiling = rune_upload_power_of_two(needed > 4096 ? needed : 4096);
    if (ceiling > (size_t)PTRDIFF_MAX) ceiling = (size_t)PTRDIFF_MAX;
    if (current < (512u << 10)) {
        if (ceiling <= (1u << 20)) return ceiling;
        size_t mid = ceiling / 2 + ceiling / 4;
        mid = (mid + quantum - 1) & ~(quantum - 1);
        return needed <= mid ? mid : ceiling;
    }
    while (current < needed) {
        size_t step = current / 2;
        if (step >= ceiling - current) return ceiling;
        current = (current + step + quantum - 1) & ~(quantum - 1);
    }
    return current < ceiling ? current : ceiling;
}

static inline size_t rune_upload_trim(RuneGLUploadCooldown *state, size_t current,
                                      size_t used, size_t minimum) {
    size_t needed = used > minimum ? used : minimum;
    size_t target = rune_upload_power_of_two(needed);
    if (current <= minimum || target >= current) {
        *state = (RuneGLUploadCooldown){0};
    } else if (needed <= current / 4) {
        *state = (RuneGLUploadCooldown){0};
        return target;
    } else if (target <= current / 2) {
        if (state->quiet_ticks < 4) ++state->quiet_ticks;
        if (state->quiet_ticks >= 4) {
            if (!used) {
                *state = (RuneGLUploadCooldown){0};
                return target;
            }
            state->deferred = target;
        }
    } else {
        *state = (RuneGLUploadCooldown){0};
    }
    return 0;
}

static inline size_t rune_upload_demand(RuneGLUploadCooldown *state, size_t current, size_t needed) {
    if (needed > current / 2) {
        *state = (RuneGLUploadCooldown){0};
    } else if (state->deferred) {
        size_t target = rune_upload_power_of_two(needed);
        if (target < state->deferred) target = state->deferred;
        *state = (RuneGLUploadCooldown){0};
        if (target < current) return target;
    }
    return 0;
}

#endif

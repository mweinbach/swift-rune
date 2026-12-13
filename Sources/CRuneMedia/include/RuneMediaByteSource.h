#ifndef RUNE_MEDIA_BYTE_SOURCE_H
#define RUNE_MEDIA_BYTE_SOURCE_H
#include <stddef.h>
#include <stdint.h>

/* Borrowed by open. Native readers retain the provider before escaping
 * and release it after their last callback. Distinct readers can seek
 * independently. A read returns bytes, 0 at EOF, or -1 on failure. */
typedef struct RuneMediaByteSource {
    void *context;
    uint64_t length;
    void (*retain)(void *context);
    void (*release)(void *context);
    int64_t (*read_at)(void *context, uint64_t offset, uint8_t *dst, size_t capacity);
} RuneMediaByteSource;

#endif

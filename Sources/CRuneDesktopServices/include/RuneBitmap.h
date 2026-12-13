#ifndef RUNE_BITMAP_H
#define RUNE_BITMAP_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The Windows clipboard bridge uses a width and height (u32 little-endian)
   followed by top-down straight-alpha RGBA pixels. Keep this codec portable
   so the on-wire data can be tested without a window or a system clipboard. */
#define RUNE_BITMAP_PIXELS (64u * 1024u * 1024u)
#define RUNE_DIB_LIMIT (4u * RUNE_BITMAP_PIXELS + 4u * 1024u * 1024u)
#define RUNE_DIB_V5_HEADER 124u

typedef enum RuneDibStatus {
    RUNE_DIB_INVALID = 0,
    RUNE_DIB_DECODED = 1,
    RUNE_DIB_UNSUPPORTED = 2
} RuneDibStatus;

/* On success, free(*result) after use. Only RUNE_DIB_UNSUPPORTED permits
   a platform decoder to handle a size-checked legacy format. */
RuneDibStatus rune_dib_decode(const uint8_t *data, size_t size, uint8_t **result, size_t *length);
int rune_dib_encode_v5(const uint8_t *bitmap, size_t length, uint8_t *data, size_t size);

#ifdef __cplusplus
}
#endif
#endif

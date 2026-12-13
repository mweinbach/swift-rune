#ifndef CRUNE_BROTLI_H
#define CRUNE_BROTLI_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/** Returns 1 for an exact match, 2 for a size mismatch, and 0 for malformed
 *  or incomplete input. On success or a size mismatch, written gives the
 *  decoded byte count, capped at output_count + 1. Partial output is invalid. */
int rune_brotli_decode_sized(const uint8_t *input, size_t input_count,
                             uint8_t *output, size_t output_count, size_t *written);

/** Decodes exactly one Brotli stream into caller-provided storage.
 *  Returns one only when all input was consumed and exactly output_count
 *  bytes were produced. The caller must discard partial output on failure. */
int rune_brotli_decode(const uint8_t *input, size_t input_count,
                       uint8_t *output, size_t output_count);

#ifdef __cplusplus
}
#endif
#endif

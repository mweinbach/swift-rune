#ifndef RUNE_HEIF_H
#define RUNE_HEIF_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The encoded input, every image and its unpacked plane live until release.
 * Callers must check both declared sizes before asking the codec for pixels. */
typedef struct {
    void *context, *handle, *image;
    int ispe_width, ispe_height, width, height;
    int has_alpha, premultiplied, stride;
    const uint8_t *plane;
    size_t icc_size;
    int primaries, transfer;
    int error, suberror;
    const char *message;
} RuneHEIFImage;

int rune_heif_available(void);
void rune_heif_open(RuneHEIFImage *, const uint8_t *, size_t, int max_side);
void rune_heif_decode(RuneHEIFImage *);
int rune_heif_icc(const RuneHEIFImage *, uint8_t *, size_t);
void rune_heif_release(RuneHEIFImage *);

#ifdef __cplusplus
}
#endif
#endif

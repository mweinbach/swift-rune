#ifndef RUNE_DESKTOP_IMAGES_H
#define RUNE_DESKTOP_IMAGES_H
#include "RuneHEIF.h"

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define RUNE_IMAGE_MAX_SIDE 8192u
#define RUNE_IMAGE_MAX_BYTES (256u * 1024u * 1024u)

/* Retained UI frames have a straight RGBA canvas plus the premultiplied mip chain. */
static inline int rune_image_animation_fits(uint32_t width, uint32_t height, uint32_t frames) {
    if (!width || !height || width > RUNE_IMAGE_MAX_SIDE || height > RUNE_IMAGE_MAX_SIDE)
        return 0;
    uint64_t bytes = (uint64_t)width * height * 4;
    for (;;) {
        bytes += (uint64_t)width * height * 4;
        if (width == 1 && height == 1) break;
        width = width > 1 ? width / 2 : 1;
        height = height > 1 ? height / 2 : 1;
    }
    return frames <= RUNE_IMAGE_MAX_BYTES / bytes;
}

/* Pixels are straight-alpha sRGB RGBA and remain valid for the callback only. */
typedef int (*RuneImageEmit)(void *context, uint32_t width, uint32_t height,
                             const uint8_t *straight_rgba, size_t row_bytes,
                             double duration_seconds);

#if defined(_WIN32) || defined(__APPLE__)
/* App icons are rendered synchronously on the caller's decoder thread.
 * 1 means success, -1 means no application icon, 0 indicates a rendering error. */
int rune_image_app_icon(const uint16_t *path, size_t length, uint32_t size,
                        RuneImageEmit emit, void *context);
#endif

/* A zero max_dimension preserves the original size. GIF reports its raw
 * repeat count, UINT32_MAX when absent, and zero for unlimited repetition.
 * WebP reports its total play count. Return zero to stop frame delivery. */
int rune_image_decode(const uint8_t *data, size_t size, uint32_t max_dimension,
                      uint32_t *loop_count, RuneImageEmit emit, void *context,
                      char *error, size_t error_size);

#if defined(__linux__) || defined(_WIN32)
/* Optional versioned system codecs. The output must match the exact dimensions
 * accepted by header preflight. JPEG XL may transpose these for orientation.
 * Returns 1 for success, 0 for invalid data, -1 when the codec is unavailable. */
enum { RUNE_IMAGE_AVIF = 1, RUNE_IMAGE_JXL = 2 };
int rune_image_modern_available(int format);
int rune_image_decode_modern(int format, const uint8_t *data, size_t size,
                             uint32_t *width, uint32_t *height, size_t working_bytes,
                             uint8_t *rgba, size_t output_bytes);
#endif

#if defined(__linux__) && !defined(__ANDROID__)
/* A decoder-owned profile for composited straight-alpha WebP canvases.
 * The transform is private to a single cursor. Its input is borrowed. */
void *rune_image_rgba_profile(const uint8_t *icc, size_t length);
int rune_image_apply_rgba_profile(void *profile, uint8_t *rgba, size_t length);
void rune_image_release_rgba_profile(void *profile);

/* PNG and DCT-scaled JPEG stream RGB/RGBA rows from a validated encoded source.
 * Row storage is borrowed for one synchronous callback. A zero return cancels decoding.
 * Returns 1 for success, 0 for errors, -1 when the general decoder should be used. */
typedef int (*RuneImageRow)(void *context, uint32_t width, uint32_t height,
                            int channels, const uint8_t *samples, size_t count);
int rune_image_decode_rows(const uint8_t *data, size_t size,
                           uint32_t width, uint32_t height, uint32_t target_width, uint32_t target_height,
                           uint64_t max_source_alloc, RuneImageRow row, void *context,
                           char *error, size_t error_size);
#endif

#ifdef __ANDROID__
/* Binds the framework bitmap decoder to this application's class loader. */
void rune_image_android_attach(void *activity);
#endif

#ifdef __cplusplus
}
#endif
#endif

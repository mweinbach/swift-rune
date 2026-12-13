#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Sends interleaved, signed 16-bit PCM. Returning zero stops decoding.
typedef int (*RuneForeignAudioPCM)(void *context, uint32_t rate, uint32_t channels,
                                  const int16_t *samples, size_t sample_count);

/// Ogg, Matroska or WebM in memory. The demuxer cannot open external URLs.
/// The input, context and callback are borrowed until this function returns.
int rune_foreign_audio_decode(const uint8_t *data, size_t count,
                              RuneForeignAudioPCM callback, void *context,
                              char *error, size_t error_capacity);

/// Raw interleaved float PCM for AudioClip. The caller chooses whether to
/// apply OpusHead pre-skip and the Ogg end granule after decoding.
/// Vorbis block overlap is discarded before the first audio sample.
typedef int (*RuneForeignClipPCM)(void *context, uint32_t rate, uint32_t channels,
                                 const float *samples, size_t sample_count);

int rune_foreign_audio_decode_clip(const uint8_t *data, size_t count,
                                   RuneForeignClipPCM callback, void *context,
                                   uint16_t *opus_pre_skip, char *error, size_t error_capacity);

#ifdef __cplusplus
}
#endif

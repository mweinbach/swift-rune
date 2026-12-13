#pragma once

/* A fresh, audio-only, or confirmed hardware reader can seek in place.
   Once CPU video has started, replace the reader while retaining its source
   to avoid a decoder deadlock between concurrent ReadSample and seek calls. */
typedef struct RuneMFReaderState {
    int streaming;
    int hardware;
} RuneMFReaderState;
static inline void rune_mf_reader_read(RuneMFReaderState *state) { state->streaming = 1; }
static inline void rune_mf_reader_hardware(RuneMFReaderState *state) {
    state->hardware = state->streaming = 1;
}
static inline int rune_mf_reader_rebuild_on_seek(RuneMFReaderState *state, int has_video) {
    int rebuild = has_video && state->streaming && !state->hardware;
    if (rebuild) state->streaming = 0;
    return rebuild;
}

#ifdef _WIN32
#include <stddef.h>
#include <stdint.h>
#include "RuneMediaByteSource.h"
#ifdef __cplusplus
extern "C" {
#endif

struct RuneMedia;
struct RuneMediaInfo;
typedef struct RuneMediaPicture RuneMediaPicture;
typedef struct RunePictureInfo {
    uint32_t width, height, natural_width;
    int full_range, bt709;
} RunePictureInfo;

/* A nonempty extension selects strict local path or provider resolution.
   An empty extension selects a remote URL. Probes read container metadata
   and negotiate a decoder only if the video dimensions are missing. */
struct RuneMedia *rune_mf_open(const char *uri, const char *extension, const RuneMediaByteSource *stream,
                               int audio_only, int headless, int probe, const int64_t *adapter_luid,
                               struct RuneMediaInfo *info, RunePictureInfo *picture,
                               char *error, size_t capacity);

/* Independent, thread-confined float PCM reader. A sample is borrowed
   throughout the callback only. Read returns 1 for progress, 0 at EOS,
   or -1 on a decode failure. */
typedef struct RuneMediaAudioReader RuneMediaAudioReader;
typedef int (*RuneMediaSamples)(void *context, double pts, const uint8_t *pcm, size_t byte_count);
RuneMediaAudioReader *rune_mf_audio_open(const char *uri, const char *extension, const RuneMediaByteSource *stream,
                                         uint32_t *rate, uint16_t *channels, char *error, size_t capacity);
int rune_mf_audio_seek(RuneMediaAudioReader *reader, double seconds, char *error, size_t capacity);
int rune_mf_audio_read(RuneMediaAudioReader *reader, RuneMediaSamples emit, void *context, char *error, size_t capacity);
void rune_mf_audio_close(RuneMediaAudioReader *reader);
void rune_mf_clock_land(struct RuneMedia *media, double position);
void rune_mf_clock_nudge(struct RuneMedia *media, double correction);

/* Opens a live player on the renderer's adapter. A null LUID uses the default adapter.
   Software decoding, and finally the legacy RGB path, remain available on unsupported systems. */
struct RuneMedia *rune_media_open_video(const char *uri, const int64_t *adapter_luid,
                                        struct RuneMediaInfo *info, RunePictureInfo *picture,
                                        char *error, size_t capacity);
/* Headless Rune surfaces use deterministic CPU-decoded NV12 and the same track geometry. */
struct RuneMedia *rune_media_open_still(const char *uri, struct RuneMediaInfo *info, RunePictureInfo *picture,
                                        char *error, size_t capacity);
/* 1 transfers an NV12 picture; 0 means no new picture/free slot; 2 selects
   rune_media_frame for a legacy RGB reader; -1 reports an error. If retaining_time
   is nonnegative the caller already owns the picture at that sample PTS. */
int rune_media_picture(struct RuneMedia *media, double seconds, double retaining_time, RuneMediaPicture **picture,
                       char *error, size_t capacity);
/* A non-null texture is an immutable subresource-zero ID3D11Texture2D. Software
   decoder output additionally exposes packed Y followed by UV via rune_media_picture_bytes. */
void *rune_media_picture_texture(const RuneMediaPicture *picture);
/* Colorimetry for this sample, including media type updates made after decoding begins. */
RunePictureInfo rune_media_picture_info(const RuneMediaPicture *picture);
/* True if MF delivered an IMFDXGIBuffer and the decoder picture was copied entirely on its D3D device. */
int rune_media_picture_dxgi_source(const RuneMediaPicture *picture);
const uint8_t *rune_media_picture_bytes(const RuneMediaPicture *picture);
void rune_media_picture_release(RuneMediaPicture *picture);
/* Timestamp of the most recent delivered sample, negative before the first. */
#ifdef __cplusplus
}
#endif
#endif

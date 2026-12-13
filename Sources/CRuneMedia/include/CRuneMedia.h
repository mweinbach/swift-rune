#ifndef C_RUNE_MEDIA_H
#define C_RUNE_MEDIA_H

#include <stddef.h>
#include <stdint.h>
#include "RuneMicrophone.h"
#include "RuneAudioOutput.h"
#include "RuneVideoClock.h"
#include "RuneMediaByteSource.h"
#include "RuneWindowsMedia.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneMedia RuneMedia;

/* Decode the first audio track in an in-memory asset. Each callback borrows one complete
 * interleaved little-endian float block on the calling thread. Returning zero cancels decoding.
 * The decoder never retains the input bytes, callback, or context after returning. */
typedef int (*RuneClipSamples)(void *context, uint32_t sample_rate, uint32_t channels,
                               const void *pcm, size_t byte_count);
int rune_clip_decode(const uint8_t *bytes, size_t length, int raw_timeline,
                     RuneClipSamples emit, void *context, char *error, size_t capacity);

typedef struct RuneMediaInfo {
    uint32_t width, height; /* decoded dimensions in track storage orientation; zero for audio-only */
    int has_audio;
    int rotation_clockwise; /* clockwise degrees to display the stored pixels upright */
    double duration; /* seconds, negative if unknown */
    double frame_duration; /* seconds, zero if unknown */
} RuneMediaInfo;

/* URI is UTF-8 and starts with file:, http: or https:. The caller serializes all
 * operations on one handle. The backend can be entered from different threads.
 * audio_only discards video and requires playable audio. Headless plays no audio.
 * All non-frame calls returning int return one on success and zero on failure.
 * Error buffers are NUL-terminated UTF-8 diagnostics. */
RuneMedia *rune_media_open(const char *uri, int audio_only, int headless,
                           RuneMediaInfo *info, char *error, size_t capacity);
#if defined(__linux__) && !defined(__ANDROID__)
/* Header bytes contain repeated NUL-terminated name and value pairs. */
RuneMedia *rune_gst_open(const char *uri, const RuneMediaByteSource *stream,
                         const uint8_t *headers, size_t headers_length,
                         int audio_only, int headless, int packed_rgb,
                         RuneMediaInfo *info, char *error, size_t capacity);

/* The still reader may advance a muted, non-realtime pipeline to the
 * next presentation timestamp to avoid a seek per sample. */
int rune_gst_seek_before(RuneMedia *media, double seconds, char *error, size_t capacity);
int rune_gst_scan(RuneMedia *media, int active, char *error, size_t capacity);
void rune_gst_current_info(const RuneMedia *media, RuneMediaInfo *info);
int rune_gst_seeking(const RuneMedia *media);
int rune_gst_waiting_for_video(const RuneMedia *media);
int rune_gst_is_wide_gamut(const RuneMedia *media);

typedef struct RuneGstPlane {
    const uint8_t *base;
    size_t length;
    size_t offset;
    int stride;
} RuneGstPlane;

typedef struct RuneGstPicture {
    uint32_t width, height;
    const char *format;
    const char *colorimetry;
    int mirrored;
    RuneGstPlane primary, chroma;
} RuneGstPicture;

/* The sample and all strings are borrowed only during the callback. */
typedef int (*RuneGstPictureSink)(void *context, const RuneGstPicture *frame);
int rune_gst_frame(RuneMedia *media, double seconds, RuneGstPictureSink sink, void *context,
                   char *error, size_t capacity);
#endif
void rune_media_close(RuneMedia *media);

/* A dedicated still reader can opt into one seek followed by a single keyframe sample.
 * Last-picture time is the actual presented PTS, or negative before the first frame. */
void rune_media_set_keyframe_only(RuneMedia *media, int keyframe_only);
double rune_media_last_picture_time(const RuneMedia *media);

/* Copy tightly packed, top-down BGRA8 in track storage orientation into pixels.
 * Seconds >= 0 selects a frame by timestamp; negative retrieves the current
 * playing or paused sample without issuing an additional seek.
 * Return 1 for a frame, 0 if no frame is ready, -1 on failure. */
int rune_media_frame(RuneMedia *media, double seconds, uint8_t *pixels, size_t length,
                     char *error, size_t capacity);

/* A negative seek time preserves the current position. */
int rune_media_transport(RuneMedia *media, int playing, double seek_seconds,
                         double rate, double volume, int muted, char *error, size_t capacity);
int rune_media_status(RuneMedia *media, double *seconds, int *ended, char *error, size_t capacity);

#ifdef __cplusplus
}
#endif
#endif
